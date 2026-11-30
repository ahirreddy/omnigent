// Device-local default for a busy composer. Enter requests native steering
// when enabled and native queueing otherwise. Each requires a live capability.

import { createStoredChoicePreference } from "./storedChoicePreference";

const STORAGE_KEY = "omnigent:always-steer";

export const DEFAULT_ALWAYS_STEER = true;

const preference = createStoredChoicePreference(
  STORAGE_KEY,
  ["false", "true"],
  DEFAULT_ALWAYS_STEER ? "true" : "false",
);

/**
 * Read the persisted "always steer" preference. Returns the default (on) when
 * nothing is stored, on a server render (no `window`), or when the stored value
 * is malformed — never throws, so a corrupt entry can't break the app.
 */
export function readAlwaysSteer(): boolean {
  return preference.read() === "true";
}

/**
 * Persist the "always steer" preference and notify readers on screen. Swallows
 * quota/access errors so a failed write can't break the app.
 */
export function writeAlwaysSteer(value: boolean): void {
  preference.write(value ? "true" : "false");
}

/** Live value of the preference, including changes from ⌘K or another window. */
export function useAlwaysSteer(): boolean {
  return preference.use() === "true";
}
