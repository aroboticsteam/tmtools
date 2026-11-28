/// <reference types="vitest/config" />
import react from '@vitejs/plugin-react'
import { defineConfig } from 'vite'

// https://vite.dev/config/
//
// The backend (FastAPI/uvicorn) runs on http://localhost:8000 in dev
//. We proxy /api, /auth, /admin_login and /ws under the Vite dev server's own origin so the browser never
// needs CORS and cookies set by the backend are same-site. In production
// the built SPA is served by the same origin as the backend (Traefik
// IngressRoute), so no proxy/base-URL config is needed
// there either — VITE_API_BASE_URL only ever needs to be set for a dev
// server pointed at a non-default backend port/host.
const backendTarget = process.env.VITE_API_BASE_URL || 'http://localhost:8000'

export default defineConfig({
  // Everything is served from the root, including the GitHub Pages demo on its custom domain.
  // Set VITE_BASE=/tmtools/ to build the demo for the project URL (https://<org>.github.io/tmtools/).
  base: process.env.VITE_BASE || '/',
  plugins: [react()],
  test: {
    environment: 'jsdom',
    setupFiles: ['./src/test/setup.ts'],
    css: false,
    include: ['src/**/*.test.{ts,tsx}'],
  },
  server: {
    // Allows a local Traefik reverse proxy (local-testing/docker-compose.proxy.yml)
    // fronting this dev server at https://vex.localhost to forward requests
    // here — Vite 5+ rejects unrecognized Host headers by default.
    host: true,
    allowedHosts: ['vex.localhost', '.vex.localhost'],
    proxy: {
      '/api': { target: backendTarget, changeOrigin: true },
      '/healthz': { target: backendTarget, changeOrigin: true },
      '/readyz': { target: backendTarget, changeOrigin: true },
      '/auth': { target: backendTarget, changeOrigin: true },
      // GET /admin_login is intentionally NOT proxied: the backend serves
      // its own plain-HTML fallback page at that path (backend/routers/auth.py),
      // but this SPA has its own React route at /admin_login (pages/AdminLogin.tsx)
      // that should render instead when a browser navigates there directly.
      // Only the POST (the actual credential submission) needs to reach the
      // backend, so `bypass` skips the proxy for anything else and lets
      // Vite fall through to the SPA's index.html/client-side routing.
      '/admin_login': {
        target: backendTarget,
        changeOrigin: true,
        bypass: (req) => (req.method === 'POST' ? undefined : req.url),
      },
      // The public/OBS pages (/site, /room, /prompter, /overlay, /replay, /notify) are
      // SPA routes now, so the dev server renders them itself; only API, auth and sockets proxy.
      '/ws': { target: backendTarget, changeOrigin: true, ws: true },
    },
  },
})
