export function notFoundHandler(req, res) {
  res.status(404).json({
    ok: false,
    error: `Route not found: ${req.method} ${req.originalUrl}`,
  });
}

export function errorHandler(err, req, res, _next) {
  const status = err.statusCode || err.status || (err.name === 'ValidationError' ? 400 : 500);
  if (status >= 500) {
    console.error('[API Error]', err);
  }
  res.status(status).json({
    ok: false,
    error: err.message || 'Internal Server Error',
  });
}

export function asyncHandler(fn) {
  return (req, res, next) => Promise.resolve(fn(req, res, next)).catch(next);
}
