import crypto from 'node:crypto';
import { asyncHandler } from '../middleware/errorHandler.js';
import { Account } from '../models/Account.js';
import { Category } from '../models/Category.js';
import { User } from '../models/User.js';
import { recordAudit } from '../services/auditService.js';
import { uuidv7 } from '../sync/uids.js';
import { ensureSeededIfEmpty } from '../utils/defaults.js';
import {
  hashPassword,
  signUserToken,
  verifyMasterCredentials,
  verifyPassword,
} from '../utils/auth.js';
import { isValidEmail, validatePassword } from '../utils/validation.js';

function serializeUser(user) {
  return {
    userId: user.userId,
    email: user.email,
    name: user.name || '',
    hasMigratedLocalData: Boolean(user.hasMigratedLocalData),
    isActive: user.isActive !== false,
    lastLoginAt: user.lastLoginAt,
    createdAt: user.createdAt,
  };
}

// Used to equalise response time when the email is unknown (prevents user enumeration by timing).
let dummyHashPromise = null;
function getDummyHash() {
  dummyHashPromise ??= hashPassword(crypto.randomBytes(16).toString('hex'));
  return dummyHashPromise;
}

export const registerUser = asyncHandler(async (req, res) => {
  const email = String(req.body?.email || '').trim().toLowerCase();
  const password = String(req.body?.password || '');
  const name = String(req.body?.name || '').trim().slice(0, 100);
  const hasExistingData = Boolean(req.body?.hasExistingData);

  if (!isValidEmail(email)) {
    return res.status(400).json({ ok: false, error: 'Please enter a valid email address.' });
  }
  const passwordError = validatePassword(password);
  if (passwordError) {
    return res.status(400).json({ ok: false, error: passwordError });
  }

  const existing = await User.findOne({ email }).lean();
  if (existing) {
    return res.status(409).json({
      ok: false,
      error: 'An account with this email already exists. Please sign in or reset password.',
    });
  }

  const user = await User.create({
    userId: `usr_${uuidv7()}`,
    email,
    name,
    passwordHash: await hashPassword(password),
    hasMigratedLocalData: hasExistingData,
    isActive: true,
    lastLoginAt: new Date(),
  });

  if (!hasExistingData) {
    await ensureSeededIfEmpty({ Account, Category }, user.userId);
  }

  await recordAudit({
    workspaceId: user.userId,
    actorRole: 'user',
    actorId: user.userId,
    action: 'user_registered',
    outcome: 'success',
    req,
    details: { hasExistingData },
  });

  res.status(201).json({
    ok: true,
    token: signUserToken(user),
    user: serializeUser(user),
  });
});

export const loginUser = asyncHandler(async (req, res) => {
  const email = String(req.body?.email || '').trim().toLowerCase();
  const password = String(req.body?.password || '');

  if (!isValidEmail(email) || !password || password.length > 256) {
    return res.status(400).json({ ok: false, error: 'Email and password are required.' });
  }

  const user = await User.findOne({ email });
  const passwordOk = await verifyPassword(password, user ? user.passwordHash : await getDummyHash());
  if (!user || !passwordOk) {
    await recordAudit({
      workspaceId: user?.userId || null,
      actorRole: 'anonymous',
      actorId: email,
      action: 'user_login',
      outcome: 'failure',
      req,
      details: { reason: 'invalid_credentials' },
    });
    return res.status(401).json({ ok: false, error: 'Invalid email or password.' });
  }
  if (user.isActive === false) {
    await recordAudit({
      workspaceId: user.userId,
      actorRole: 'user',
      actorId: user.userId,
      action: 'user_login',
      outcome: 'denied',
      req,
      details: { reason: 'account_disabled' },
    });
    return res.status(403).json({ ok: false, error: 'Account has been deactivated. Contact administrator.' });
  }

  user.lastLoginAt = new Date();
  await user.save();

  await recordAudit({
    workspaceId: user.userId,
    actorRole: 'user',
    actorId: user.userId,
    action: 'user_login',
    outcome: 'success',
    req,
  });

  res.json({
    ok: true,
    token: signUserToken(user),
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
    await recordAudit({
      actorRole: 'anonymous',
      actorId: masterId.slice(0, 128),
      action: 'user_reset_with_master',
      outcome: 'failure',
      req,
      details: { reason: 'invalid_master_credentials' },
    });
    return res.status(401).json({ ok: false, error: 'Invalid Master ID or Master Password.' });
  }

  if (!isValidEmail(currentEmail)) {
    return res.status(400).json({ ok: false, error: 'Enter the current account email to reset.' });
  }
  const passwordError = validatePassword(newPassword, 'New password');
  if (passwordError) {
    return res.status(400).json({ ok: false, error: passwordError });
  }
  if (newEmailRaw && !isValidEmail(newEmailRaw)) {
    return res.status(400).json({ ok: false, error: 'New email format is invalid.' });
  }

  const user = await User.findOne({ email: currentEmail });
  if (!user) {
    return res.status(404).json({ ok: false, error: `No registered account found for ${currentEmail}.` });
  }

  if (newEmailRaw && newEmailRaw !== user.email) {
    const taken = await User.findOne({ email: newEmailRaw }).lean();
    if (taken) {
      return res.status(409).json({ ok: false, error: `Email ${newEmailRaw} is already used by another user.` });
    }
    user.email = newEmailRaw;
  }

  user.passwordHash = await hashPassword(newPassword);
  user.tokenVersion = (user.tokenVersion || 0) + 1; // sign out every other device
  user.lastLoginAt = new Date();
  await user.save();

  await recordAudit({
    workspaceId: user.userId,
    actorRole: 'user',
    actorId: user.userId,
    action: 'user_reset_with_master',
    outcome: 'success',
    req,
    details: { emailChanged: Boolean(newEmailRaw) },
  });

  res.json({
    ok: true,
    message: 'Credentials updated successfully.',
    token: signUserToken(user),
    user: serializeUser(user),
  });
});

export const getCurrentUser = asyncHandler(async (req, res) => {
  if (req.auth?.role === 'admin') {
    return res.json({ ok: true, role: 'admin', admin: { id: req.auth.adminId } });
  }

  const user = await User.findOne({ userId: req.auth.userId }).lean();
  if (!user) {
    return res.status(404).json({ ok: false, error: 'User not found' });
  }

  res.json({ ok: true, role: 'user', user: serializeUser(user) });
});
