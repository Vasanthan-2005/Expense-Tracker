import { env } from '../config/env.js';

export class HttpError extends Error {
  constructor(statusCode, message) {
    super(message);
    this.statusCode = statusCode;
  }
}

export function notFoundHandler(req, res) {
  res.status(404).json({
    ok: false,
    error: `Route not found: ${req.method} ${req.path}`,
  });
}

function resolveStatus(err) {
  if (err.statusCode || err.status) return err.statusCode || err.status;
  if (err.name === 'ValidationError' || err.name === 'CastError') return 400;
  if (err.code === 11000) return 409;
  return 500;
}

export function errorHandler(err, req, res, _next) {
  const status = resolveStatus(err);

  if (status >= 500) {
    console.error(`[API Error] ${req.method} ${req.path}`, err);
  }

  if (res.headersSent) {
    return res.end();
  }

  let message;
  if (status >= 500) {
    message = env.isProduction ? 'Internal Server Error' : err.message || 'Internal Server Error';
  } else if (err.code === 11000) {
    message = 'A record with the same identifier already exists.';
  } else if (err.type === 'entity.parse.failed') {
    message = 'Malformed JSON request body.';
  } else if (err.type === 'entity.too.large') {
    message = 'Request body is too large.';
  } else {
    message = err.message || 'Bad Request';
  }

  res.status(status).json({ ok: false, error: message });
}

export function asyncHandler(fn) {
  return (req, res, next) => Promise.resolve(fn(req, res, next)).catch(next);
}
