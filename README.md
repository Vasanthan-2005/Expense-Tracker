# Expense Tracker Monorepo

Offline-first personal expense tracker with multi-user background MongoDB synchronization and a Master-protected web analytics & management console.

## Folder Structure

```
Expense-Tracker/
├── backend/   # Node.js + Express + Mongoose REST, Auth & Sync API
├── mobile/    # Flutter Android/Desktop offline-first app (SQLite + Sync Outbox + Onboarding)
└── website/   # React + Vite Admin Console for per-user & platform statistics
```

## Architecture & Authentication Flow

1. **Existing & New Users on Mobile (`mobile/`)**:
   - **Existing Users (App Update)**: Detects existing local SQLite transactions (`expenses`, `incomes`, `transfers`, custom categories/accounts), prompts the user to create an Email & Password, and maps/pushes all existing local data automatically to their personal MongoDB workspace (`userId`) in background batches. Supports offline deferred signup so the user enters the app seamlessly even without network and registers/pushes once online.
   - **New Users**: Sign in or create a new account directly from the Auth screen.
   - **Forgot Password / Reset ID & Password**: Users can verify using the **Master ID** and **Master Password** configured in `backend/.env` (`MASTER_ADMIN_ID`, `MASTER_ADMIN_PASS`) to reset their email or password without losing data.

2. **Node.js Backend (`backend/`)**:
   - Configure `MONGODB_URI`, `MONGODB_DB`, `MASTER_ADMIN_ID`, `MASTER_ADMIN_PASS`, and `AUTH_SECRET` in `backend/.env`.
   - Public endpoints: `GET /api/health`, `POST /api/auth/register`, `POST /api/auth/login`, `POST /api/auth/reset-with-master`, `POST /api/admin/login`.
   - Protected user endpoints isolate data strictly per authenticated user (`userId`), while Master Admin endpoints (`/api/admin/users`, `?workspaceId=...`) allow user-level statistics and management across all users.

3. **Web Admin Console (`website/`)**:
   - Requires Master Admin login (`MASTER_ADMIN_ID` / `MASTER_ADMIN_PASS`).
   - Provides platform-wide statistics, a user directory with per-user metrics, user selection across Overview/Expenses/Accounts/Categories/Settings, and admin credential reset.

## Running Locally

```bash
# Backend (Node >= 20.19)
cd backend && cp .env.example .env   # fill in MONGODB_URI etc.
npm install && npm run dev            # http://localhost:5000/api/health
npm test                              # unit + integration tests (in-memory MongoDB)

# Admin website
cd website && npm install && npm run dev   # http://localhost:5173 (proxies /api to :5000)

# Mobile
cd mobile && flutter pub get && flutter test && flutter run
```

## Production Deployment

### Backend
Set these environment variables on the host. With `NODE_ENV=production` the server **refuses to start** if any are missing or weak:

| Variable | Requirement |
| --- | --- |
| `NODE_ENV` | `production` |
| `MONGODB_URI`, `MONGODB_DB` | Atlas connection string / database name |
| `AUTH_SECRET` | ≥ 32 random chars (`openssl rand -hex 32`). Rotating it signs everyone out. |
| `MASTER_ADMIN_ID`, `MASTER_ADMIN_PASS` | Password ≥ 12 chars, not the example value. Rotating it signs out all admin sessions. |
| `CORS_ORIGINS` | Exact origin(s) of the admin website, e.g. `https://admin.example.com` |
| `TRUST_PROXY` | Number of proxies in front of the app (Render/Heroku: `1`, the default) |

Security behaviour:
- Per-IP rate limits on sign-in (10 failures / 15 min), registration (10 / hour), and master-credential endpoints (5 failures / hour). Limits are kept in memory, so they apply per instance. Use a shared store (e.g. Redis) if you run several instances.
- User tokens last 90 days and admin tokens 12 hours. A master or admin credential reset, or deleting the user, revokes all of that user's existing tokens.
- When MongoDB is unreachable, DB-backed routes answer `503` immediately and the server keeps retrying the connection. `GET /api/health` always answers and reports the database status.

### Admin website
Build with `VITE_API_BASE_URL=https://<your-backend>/api npm run build` and serve `website/dist/` from the origin listed in `CORS_ORIGINS`.

### Android release signing
Every release **must be signed with the same key**, otherwise installed apps cannot update. Create the key once and keep it safe; losing it means users must uninstall and reinstall.

```bash
keytool -genkey -v -keystore release.jks -keyalg RSA -keysize 2048 -validity 10000 -alias expense-tracker
base64 -w0 release.jks   # value for the ANDROID_KEYSTORE_BASE64 secret
```

Add the GitHub repository secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`. Pushing a tag such as `v1.2.3` builds an APK with versionName `1.2.3` (the in-app updater compares against the tag) and publishes it. The release workflow fails if the secrets are missing, rather than publishing a debug-signed APK.

For local release builds, create `mobile/android/key.properties` (git-ignored):

```properties
storeFile=/absolute/path/to/release.jks
storePassword=...
keyAlias=expense-tracker
keyPassword=...
```

Release builds only allow **HTTPS** backend URLs. Debug builds also accept `http://` for LAN development.

## Deleting
A record deleted in the app or on the website leaves its MongoDB collection. `sync_tombstones` tells the other devices, keeps older copies from coming back, and holds a full copy (`snapshot`) for recovery.

## Known Limitations
- `GET /api/admin/users` computes statistics in memory across all users. That is fine for hundreds of users, but should move to MongoDB aggregation pipelines before large-scale use.
