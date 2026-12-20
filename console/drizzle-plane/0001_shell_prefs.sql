-- Console Unit 1 data-plane DDL (Databend, applied via BendSQL/HTTP query API).
-- Recorded here as reviewed text; applied by console/scripts/plane-smoke.ts
-- and by the server on first use is NOT done — application is an explicit
-- operator step so a missing database reads as plane "down", never as a
-- silently auto-created store.
CREATE DATABASE IF NOT EXISTS omega_console;
CREATE TABLE IF NOT EXISTS omega_console.shell_prefs (
  actor STRING NOT NULL,
  nav_width INT NOT NULL,
  nav_collapsed BOOLEAN NOT NULL,
  last_view STRING NOT NULL,
  updated_at TIMESTAMP NOT NULL
);
