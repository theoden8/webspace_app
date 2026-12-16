## 1. Specify

- [x] 1.1 `specs/content-blocker/spec.md`: CB-024 to CB-027, CB-002's defaults.
- [x] 1.2 `specs/legal/spec.md`: LICENSE-002 names downloaded code.

## 2. Engine

- [x] 2.1 Trusted lists parse with the engine's trust bit; a cached engine keeps it (Rust tests).
- [x] 2.2 `ws_engine_use_scriptlets`: scriptlets beside the redirect stubs, none on a malformed set.

## 3. Conversion and download

- [x] 3.1 `convertUboScriptlets`: uBO's modules to the engine's scriptlets, a release of
  unknown shape read as none; held to node's reading of a real checkout (`UBO_CHECKOUT`).
- [x] 3.2 `ScriptletBundleService`: download on a tap, kept on disk, the daily check.

## 4. Page

- [x] 4.1 `content_blocker_scriptlets.js` through `PageJs.withCode`; document start and load start.
- [x] 4.2 Browser tier: before the page, under a CSP that refuses eval, once, on its host.

## 5. Settings and gates

- [x] 5.1 The settings row and its daily switch; strings in every locale.
- [x] 5.2 The copyleft gates recognise uBO's scriptlets in a build and in the repo.
