# Code Review & Fix Plan — 2026-12-12

Scope: `lib/` (app), `packages/voxel_engine_cubic/` (forked engine). Method: full read of
`lib/`, targeted audit of fork streaming/mesh/timing code, mechanical scan for multi-type files
and timing patterns, `flutter analyze`, `dart test` attempt.

---

## Findings

### Critical

**C1. The app runs on the upstream engine; the cubic-chunks fork is never exercised.**
`pubspec.yaml` depends on both `voxel_game ^0.5.0-dev` (pub.dev) and
`voxel_engine_cubic` (path, ADR-003 fork), with no overrides. `lib/main.dart:5` imports only
`package:voxel_game/voxel_game.dart`; nothing in `lib/` imports the fork. All of Phases 1–5
(cubic chunks) is dead weight until the app is rewired or upstream dropped.

**C2. `lib/content/blocks.dart` is broken, unused, duplicated.**
- Line 1: relative import `'../voxel_engine_cubic/core.dart'` resolves to
  `lib/voxel_engine_cubic/core.dart`, which does not exist → hard error.
- The body is a pasted fragment of main.dart's spec (bare constructor expressions inside
  `class GameBlocks {`) — syntactically invalid: **2,646 of the ~4,487 analyzer errors** come
  from this one file. Zero importers.

**C3. The fork's whole test suite and all examples fail to resolve.**
`pubspec.yaml:1` names the package `voxel_engine_cubic`, but 31 files under `test/` and
`example/` still import `package:voxel_engine/...`. `dart test` → "Couldn't resolve the
package 'voxel_engine'". Only `architecture_test.dart` (relative imports) loads. Every claim
of passing tests in DELIVERABLES.md predates or sidesteps this rename.

**C4. Streamer↔mesher ring contract mismatch (runtime crash once wired).**
`ChunkStreamer.ring` grew to 10 entries (`chunk_streamer.dart:69-82`, added y:-1 and y:+1) but
`ChunkMesher._build` demands exactly 9 (`chunk_mesher.dart:1112`: `ring.length != 9 → throw`).
`_dispatchMesh` builds `vols` from the full ring, so every mesh job throws ArgumentError inside
its isolate, surfaces via `_jobError`, and is rethrown by the next `update()`. The doc comment
on `build()` still documents a 9-ring.

**C5. Wrong argument mapping in generation dispatch.**
`chunk_streamer.dart:334`: `j.generate(n.x, n.z, dimension)` against
`generate(int cx, int cy, int cz, [int dimension = 0])` → `cy=n.z`, `cz=dimension`, dimension
defaults to 0. Cubes generate at swapped/lost coordinates (y is dropped entirely). The adjacent
TODO admits the call site was never migrated even though the signature already takes `cy`.

**C6. Stale test fakes still use pre-fork 2D signatures.**
`test/core/streaming/chunk_streamer_test.dart:35-37`: fake implements
`mesh(int cx, int cz, List ring)` and calls `build(cx, cz, ring)`. Even after C3's imports are
fixed these won't compile against the cubic API — tests were never migrated.

### Organization / class-per-file

**O1. `lib/main.dart` is a god file (1,192 lines).** ~880-line spec blob + six system classes
(`_Stamina`, `_DoubleTapFly`, `_Blessing`, `_Clock`, `_Tally`, `_Wave`) + handlers (`_pray`,
`_bearing`, `_waved`) + screen widget + 8 structure constants. Violates one-class-per-file and
mixes content definition with game logic.

**O2. `world_gen_spec.dart` holds 17 top-level types** (Biome, Climate, TreeSpec, Stratum…).
Defensible as a spec-type catalog, but inconsistent with the stated rule; split if strictness wins.

**O3. Small public multi-type files.** e.g. `texture_atlas_manager.dart` (manager + TileInfo),
`item_shape.dart`, `net_host.dart`, `voxel_model.dart`. Note: engine files pairing a main class
with private helpers (`_Search`/`_Heap` in pathfinder, `_Worker` in pool) are idiomatic Dart and
should stay.

**O4. Script in `lib/`.** `lib/test_texture_manager.dart` has its own `main()` — belongs in
`tool/` or as a real test; also uses bare `print`.

### Interfaces / separation of concerns

**I1. `TextureAtlasManager` mixes static state with an instance API.**
Static `_tileMap` (line 6) mutated by instance `initialize()`, read by instance getters — two
instances share state but the type doesn't say so; `normalizeBlockName` is public though it's an
implementation detail; load failures are swallowed into `print` (lines 12, 46, 67).

**I2. Dead rendering stubs.** `engine_texture_integrator.dart` is a 6-line library that only
re-exports `rootBundle`; `procedural_textures.dart` is imported by main.dart:7 but never used
(leftover from the pre-texture-pack approach; D16 uses real Faithful assets).

**I3. Silent exception swallowing.** `_DoubleTapFly.tick` wraps the flight toggle in
`try { } catch (e) { }` with no logging — hides genuine state errors behind expected ones.

### Timing — checked, mostly sound

Verified OK: `ChunkStreamer.update()` frame budget via Stopwatch; epoch guards on async gen/mesh
results (`_genEpoch`, `jobs != j`); dead-worker job recovery in the pool; drift-free dt
accumulation in `liquid_flow.dart` and `status_effects.dart` (`tick -= period`, not reset).
The real defects are C4/C5 (contract/argument bugs on the async path), plus I3's swallowed error.

---

## Fix plan

Order matters: **A** decides naming for everything downstream; **B** restores the safety net that
proves **C**; **D** cleans the app after the engine is trustworthy.

### A. Decide and wire the engine (decision needed from Zach)

Recommendation: make the fork a drop-in — rename its package back to `voxel_engine`
(`packages/voxel_engine_cubic/pubspec.yaml:1`), keep directory name, then in the app pubspec add:

```yaml
dependency_overrides:
  voxel_engine:
    path: packages/voxel_engine_cubic
```

and drop direct `voxel_game`-engine duplication concerns once verified (the kit re-exports engine
APIs; `main.dart` needs no import change if the override resolves). Alternative: keep both names
and switch imports only where needed — more churn, less clean. Do NOT leave the current "both
depend on it, neither uses it" state.

Verify: `flutter pub get`, app launches, then B.

### B. Restore the engine test suite (mechanical, ~1-2 h)

1. Fix imports in 31 files (`sed -i '' 's|package:voxel_engine/|package:<name>/|'`) or let the
   rename from A fix them all; `dart analyze` → 0 errors in `test/` and `example/`.
2. Migrate stale fakes to cubic signatures (C6): `mesh(cx, cy, cz, ring)`,
   `build(cx, cy, cz, ring)`; fake `ChunkJobs.generate` with the 4-arg form.
3. Add an end-to-end streamer test that drives real `ChunkMesher` through `ChunkStreamer` (not a
   hand-made fake mesh) over uneven terrain crossing a cube boundary — this test alone would have
   caught C4 and C5.
4. Full `dart test` green before touching anything else.

### C. Fix the fork bugs (~2-4 h)

1. **C5**: `chunk_streamer.dart:334` → `j.generate(n.x, n.y, n.z, dimension)`; delete the TODO.
2. **C4** (choose): extend `ChunkMesher` to a 10-volume ring and actually use ring[9]/ring[10]
   for top/bottom seam culling at cube boundaries — correct per ADR-003 — or revert `ring` to 9
   and drop the unused vertical entries. Extending is recommended; reverting hides the bug.
   Update `_build`'s doc, `_meshAround`, and add boundary-crossing tests from B.3.
3. Re-run suite + a headless world smoke test (walk across a chunk boundary vertically).

### D. Clean up the app layer (~2-3 h)

1. **Delete `lib/content/blocks.dart`** (broken, unused, duplicated) — or finish it as the single
   source of truth and have main.dart consume it; not both copies living forever.
2. **Split `main.dart`**: move the spec into `lib/game/spec/` (blocks/items/recipes/world/mobs as
   separate files), each system class into its own file under `lib/game/systems/`
   (`stamina_system.dart`, `clock_system.dart`, …, public names), handlers next to their systems.
   Keep `main.dart` as entry point only (~30 lines). One-class-per-file throughout.
3. Remove the unused `procedural_textures.dart` import; decide: keep the generator (if any path
   still needs runtime textures) or delete the file and the unreferenced `flutter_gpu_shaders`
   dev-dep ("Option B" comment references nothing).
4. Delete or finish `engine_texture_integrator.dart`; move `test_texture_manager.dart` → `tool/`.
5. **I1**: make `_tileMap` instance state (drop `static`) or a documented singleton; make
   `normalizeBlockName` private; replace `print` with `debugPrint`/logger and surface load errors
   instead of swallowing them. Split `TileInfo` into its own file per the rule.
6. **I3**: in `_DoubleTapFly`, replace blind try/catch with an explicit validity check (and log
   unexpected states).
7. Target: `flutter analyze` → 0 errors; treat remaining info-lints as optional cleanup.

### E. Guardrails (~30 min)

Add a script (`tool/check.sh`) running `dart analyze && dart test` in the engine and
`flutter analyze && flutter test` at root, so C2/C3-style rot can't silently return. Optionally
extend `architecture_test.dart` with a "no file has >N public types" rule if strict one-class-per-file
is enforced repo-wide (would also flag O2/O3).

---

## Open decisions for Zach

1. Fork strategy: rename-to-drop-in + dependency_overrides (recommended) vs keep two names?
2. C4 fix direction: extend mesher to use vertical neighbours (recommended, matches ADR-003) or
   revert ring to 9?
3. `procedural_textures.dart`: delete, or keep as fallback texture source?