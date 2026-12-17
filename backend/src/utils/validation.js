import { HttpError } from '../middleware/errorHandler.js';

export const MIN_PASSWORD_LENGTH = 6;
export const MAX_PASSWORD_LENGTH = 256;

export function isValidEmail(email) {
  const value = String(email || '').trim();
  return value.length <= 254 && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value);
}

/** Returns an error message, or null when the password is acceptable. */
export function validatePassword(password, label = 'Password') {
  if (password.length < MIN_PASSWORD_LENGTH) {
    return `${label} must be at least ${MIN_PASSWORD_LENGTH} characters.`;
  }
  if (password.length > MAX_PASSWORD_LENGTH) {
    return `${label} must be at most ${MAX_PASSWORD_LENGTH} characters.`;
  }
  return null;
}

/** Parses a :localId route param, throwing a 400 for anything but a safe integer. */
export function parseLocalId(raw) {
  const value = Number(raw);
  if (!Number.isSafeInteger(value)) {
    throw new HttpError(400, 'Invalid id parameter.');
  }
  return value;
}

/** Parses an optional numeric query filter; returns undefined when absent or invalid. */
export function optionalInt(raw) {
  if (raw === undefined || raw === null || raw === '') return undefined;
  const value = Number(Array.isArray(raw) ? raw[0] : raw);
  return Number.isSafeInteger(value) ? value : undefined;
}

export function parseLimit(raw, { max = 500, fallback = max } = {}) {
  const value = optionalInt(raw);
  if (value === undefined) return fallback;
  return Math.min(max, Math.max(1, value));
}

/** Accepts only YYYY-MM-DD strings (dates are stored as ISO date strings). */
export function optionalIsoDate(raw) {
  const value = Array.isArray(raw) ? raw[0] : raw;
  if (typeof value !== 'string') return undefined;
  const trimmed = value.trim().slice(0, 10);
  return /^\d{4}-\d{2}-\d{2}$/.test(trimmed) ? trimmed : undefined;
}

export function optionalYear(raw) {
  const value = optionalInt(raw);
  return value !== undefined && value >= 1970 && value <= 9999 ? value : undefined;
}

export function optionalMonth(raw) {
  const value = optionalInt(raw);
  return value !== undefined && value >= 1 && value <= 12 ? value : undefined;
}

export function escapeRegex(text) {
  return String(text).replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

/** Builds a safe case-insensitive "contains" filter from user search input. */
export function searchFilter(raw) {
  const value = Array.isArray(raw) ? raw[0] : raw;
  if (typeof value !== 'string' || !value.trim()) return undefined;
  return { $regex: escapeRegex(value.trim().slice(0, 100)), $options: 'i' };
}
