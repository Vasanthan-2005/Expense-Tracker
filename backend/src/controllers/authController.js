import crypto from 'node:crypto';
import { asyncHandler } from '../middleware/errorHandler.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { User } from '../models/User.js';
import { ensureSeededIfEmpty } from '../utils/defaults.js';
import {
  hashPassword,
  signToken,
  verifyMasterCredentials,
  verifyPassword,
} from '../utils/auth.js';

function isValidEmail(email) {
  return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(String(email || '').trim());
}

function serializeUser(user) {
  return {
    userId: user.userId,
    email: user.email,
    name: user.name || '',
    hasMigratedLocalData: Boolean(user.hasMigratedLocalData),
    lastLoginAt: user.lastLoginAt,
    createdAt: user.createdAt,
  };
}

export const registerUser = asyncHandler(async (req, res) => {
  const email = String(req.body?.email || '').trim().toLowerCase();
  const password = String(req.body?.password || '');
  const name = String(req.body?.name || '').trim();
  const hasExistingData = Boolean(req.body?.hasExistingData);

  if (!isValidEmail(email)) {
    return res.status(400).json({ ok: false, error: 'Please enter a valid email address.' });
  }
  if (password.length < 6) {
    return res.status(400).json({ ok: false, error: 'Password must be at least 6 characters.' });
  }

  const existing = await User.findOne({ email }).lean();
  if (existing) {
    return res.status(409).json({
      ok: false,
      error: 'An account with this email already exists. Please sign in or reset password.',
    });
  }

  const userId = `usr_${crypto.randomUUID()}`;
  const passwordHash = hashPassword(password);

  const user = await User.create({
    userId,
    email,
    name,
    passwordHash,
    hasMigratedLocalData: hasExistingData,
    lastLoginAt: new Date(),
  });

  if (!hasExistingData) {
    await ensureSeededIfEmpty({ Account, Category }, userId);
  }

  const token = signToken(
    { role: 'user', userId: user.userId, email: user.email },
    { expiresInSeconds: 60 * 60 * 24 * 90 }
  );

  res.status(201).json({
    ok: true,
    token,
    user: serializeUser(user),
  });
});

export const loginUser = asyncHandler(async (req, res) => {
  const email = String(req.body?.email || '').trim().toLowerCase();
  const password = String(req.body?.password || '');

  if (!isValidEmail(email) || !password) {
    return res.status(400).json({ ok: false, error: 'Email and password are required.' });
  }

  const user = await User.findOne({ email });
  if (!user || !verifyPassword(password, user.passwordHash)) {
    return res.status(401).json({ ok: false, error: 'Invalid email or password.' });
  }

  user.lastLoginAt = new Date();
  await user.save();

  const token = signToken(
    { role: 'user', userId: user.userId, email: user.email },
    { expiresInSeconds: 60 * 60 * 24 * 90 }
  );

  res.json({
    ok: true,
    token,
    user: serializeUser(user),
  });
});

export const resetWithMaster = asyncHandler(async (req, res) => {
  const masterId = String(req.body?.masterId || '');
  const masterPassword = String(req.body?.masterPassword || '');
  const currentEmail = String(req.body?.email || '').trim().toLowerCase();
  const newEmailRaw = String(req.body?.newEmail || '').trim().toLowerCase();
  const newPassword = String(req.body?.newPassword || '');

  if (!verifyMasterCredentials(masterId, masterPassword)) {
    return res.status(401).json({
      ok: false,
      error: 'Invalid Master ID or Master Password.',
    });
  }

  if (!isValidEmail(currentEmail)) {
    return res.status(400).json({ ok: false, error: 'Enter the current account email to reset.' });
  }
  if (newPassword.length < 6) {
    return res.status(400).json({
      ok: false,
      error: 'New password must be at least 6 characters.',
    });
  }
  if (newEmailRaw && !isValidEmail(newEmailRaw)) {
    return res.status(400).json({ ok: false, error: 'New email format is invalid.' });
  }

  const user = await User.findOne({ email: currentEmail });
  if (!user) {
    return res.status(404).json({
      ok: false,
      error: `No registered account found for ${currentEmail}.`,
    });
  }

  if (newEmailRaw && newEmailRaw !== user.email) {
    const taken = await User.findOne({ email: newEmailRaw }).lean();
    if (taken) {
      return res.status(409).json({
        ok: false,
        error: `Email ${newEmailRaw} is already used by another user.`,
      });
    }
    user.email = newEmailRaw;
  }

  user.passwordHash = hashPassword(newPassword);
  user.lastLoginAt = new Date();
  await user.save();

  const token = signToken(
    { role: 'user', userId: user.userId, email: user.email },
    { expiresInSeconds: 60 * 60 * 24 * 90 }
  );

  res.json({
    ok: true,
    message: 'Credentials updated successfully.',
    token,
    user: serializeUser(user),
  });
});

export const getCurrentUser = asyncHandler(async (req, res) => {
  if (req.auth?.role === 'admin') {
    return res.json({
      ok: true,
      role: 'admin',
      admin: { id: req.auth.adminId },
    });
  }

  const user = await User.findOne({ userId: req.auth.userId }).lean();
  if (!user) {
    return res.status(404).json({ ok: false, error: 'User not found' });
  }

  res.json({
    ok: true,
    role: 'user',
    user: serializeUser(user),
  });
});
