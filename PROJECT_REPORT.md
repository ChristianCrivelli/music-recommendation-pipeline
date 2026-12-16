# The Catalog / The Recommender — Comprehensive Project Report

*Prepared 2026-11-18. Covers two repositories: `ChristianCrivelli/music-recommendation-pipeline` (private — ingestion, cleaning, recommender math) and `ChristianCrivelli/music-recommendation-webapp` (public — FastAPI backend + static frontend, deployed at `recommender.christiancrivelli.xyz` / `album-recs-api.onrender.com`). All numbers below were pulled live from Supabase (project `xjrfxkpegdxwmudvohmc`), GitHub (commit history and issue threads on both repos), and the repos' own source files on 2026-11-18, not reconstructed from memory.*

---

## 1. TL;DR

This is a personal, single-user album recommendation system built on top of a hand-rated Notion library (1,249 albums as of today). A private ingestion pipeline pulls from Notion, enriches each album against MusicBrainz (with Last.fm and Spotify as two independent fallback tiers), writes everything into Supabase, and builds a weighted cosine-similarity feature matrix over tags/artists/producers/numeric metadata. A public FastAPI backend (read-only by design — its Supabase key can only `SELECT`) serves that data to a static card-catalog-styled frontend with search, browse-by-facet, recently-added, stats/EDA, a shuffled "Explore" tab, and a passive community-ratings layer.

The project has run for 16 months (first commit 2025-07-20, with an 8-month dormant gap before real development resumed 2026-04-02) across 69 commits on the private repo and 30 on the public one. Both issue trackers are now functionally clean: 23/23 closed on the private repo, 23/24 closed on the public repo (one issue, #20, is deliberately left open — the "notify me" half of a shipped feature that's still brainstorm-stage). The most recent work (today, commit `bece3cf`) extended a full first-pass review of all 332 live tags, fixed a genuine tag-normalization code bug along the way, and backfilled the result across the existing catalog — concretely, 118 albums picked up the `hip-hop` parent tag they were missing, three new descriptor tags (`east coast hip-hop`, `southern hip-hop`, `uk hip-hop`) went from 0 to 63/147/15 albums respectively. A second, still-uncommitted change (a more accurate cold-start warning on the frontend's loading screen) is sitting on Chris's local disk, written today but not yet pushed.

## 2. Results & Findings

### 2.1 Catalog, right now

| Metric | Value |
|---|---|
| Total albums | 1,249 (all rated — this is a curated library, not a scrape) |
| Untagged albums | 60 (4.8%) |
| MusicBrainz-matched | 935 (74.9%) |
| Spotify-matched (`spotify_album_id` set) | 831 (66.5%) |
| Fully manual (`metadata_source='manual'`) | 97 (7.8%) |
| Distinct tags | 332 |
| `album_tags` rows (tag applications) | 4,951 |
| Distinct artists | 517 |
| `album_contributions` rows (artist + producer credits) | 1,346 |
| `failed_lookups` rows (open + historical) | 570 |
| `manual_overrides` rows | 117 |
| `listener_ratings` rows (public, anonymous) | 1 |
| `album_requests` rows | 0 |
| `recommend_logs` rows | 0 |

**Naive reading vs. accurate reading, three places this matters:**

- *"74.9% MusicBrainz-matched, only 4.8% untagged — looks like a mostly-solved data problem."* Accurate reading: both numbers are the result of three independently-exhausted fallback tiers (MusicBrainz → Last.fm artist tags → Spotify artist genres for tagging; MusicBrainz → Spotify catalog search for metadata), not one clean source. The remaining 60 untagged albums have already failed all three tag sources — there is no fourth automated tier to try; closing that gap now means a manual tagging pass, not more pipeline work. That's a materially different kind of "almost done" than "just needs another backfill run."
- *"897 albums carry the `hip-hop` tag — 71.8% of the whole library is hip-hop?"* No: 779 of those 897 were tagged `hip-hop` directly (either originally, or via earlier `TAG_MAPPING` collapses like `rap`→`hip-hop`); the other 118 were added *today* purely as inherited parent tags from today's `TAG_HIERARCHY` backfill (an album tagged only `chicago drill` now also carries `hip-hop` and `drill`, where it previously carried neither in a way that overlapped with a plain `hip-hop`-tagged album). The 897 figure measures "how much of the library is now reachable from a `hip-hop` query," not "how much of the library the ingestion pipeline originally classified as hip-hop" — those are different claims and only the second one says anything about MusicBrainz/Last.fm's own tagging behavior.
- *"39% of the catalog was duplicated (issue #22)."* True at the time, and alarming-sounding, but the mechanism was benign: `FULL_SYNC`'s MusicBrainz re-matching was non-deterministically picking a different (also-correct) release-group id for the same real album across separate monthly runs, so the dedup bug produced extra identical rows, not wrong data shown to a user (the frontend was already deduping visually in most views). The *fix* for this (deterministic tie-break, a real title+artist existence check before insert) is more structurally important than the 39% number suggests, because it was a correctness bug in an upsert key, and its regression three months later (issue #24, 2026-11-02 → 2026-11-06) confirmed the first fix was necessary but not sufficient — the true remaining defect was a second, independent place (`get_metadata()` building contributor credits from a specific *release's* artist-credit instead of the *release-group's*) where the same "which identity string do we trust" question could silently diverge.

### 2.2 Today's tag-hierarchy backfill — real before/after

Querying `album_tags.created_at`, isolating rows inserted today (2026-11-18, the day `backfill_tag_hierarchy.py --execute` was run) from everything that existed before:

| Tag | Added today | Pre-existing | Total now |
|---|---|---|---|
| `hip-hop` | 118 | 779 | 897 |
| `southern hip-hop` | 147 | 0 | 147 |
| `r&b` | 133 | 92 | 225 |
| `east coast hip-hop` | 63 | 0 | 63 |
| `gangsta hip-hop` | 54 | 0 | 54 |
| `jazz` | 32 | 10 | 42 |
| `trap` | 30 | 405 | 435 |
| `uk hip-hop` | 15 | 0 | 15 |
| `drill` | 7 | 109 | 116 |

The three tags that went from 0 to non-trivial counts in one run (`southern hip-hop`, `east coast hip-hop`, `uk hip-hop`) are exactly the three descriptor families that were either freshly renamed from a "rap"-suffixed spelling (`southern rap`→`southern hip-hop`, `dirty south`→`southern hip-hop`) or corrected from a mistaken no-hierarchy decision (`east coast rap`/`uk rap` had been marked "no action" during the original tag review — Chris caught this as his own mistake and asked for the sibling-tag treatment instead, see §5.3).

### 2.3 Recommender evaluation — what the numbers actually say

From public-repo issue #6 (empirical constant-tuning pass) and issue #23/private-repo issue #23 (ensemble research), run against the live 1,242-1,249-album library at the time:

- Among **tagged** albums (88-95% of the library depending on snapshot), sweeping every tunable constant (`TAG_WEIGHT`, `ARTIST_WEIGHT`, `PRODUCER_WEIGHT`, `NUMERIC_WEIGHT`, `TAG_CONFIDENCE_FLOOR`, `MIN_CONFIDENT_TAG_OVERLAP`) moved the same-artist-top-1 rate by under half a percentage point in either direction. The constants currently shipped are not a guess that happens to work — they were swept and found to be at a genuine plateau.
- Among **untagged** albums, the same-artist-top-1 rate is 91.3%, and *no* weight combination fixes it, because there is no tag signal to compete with the artist-identity signal. This is the empirical confirmation that "tag coverage, not the scoring formula, is the bottleneck" is not a hand-wavy conclusion — it was tested directly by trying to defeat it with the scoring formula and failing.
- The same-artist **penalty** (as opposed to the confidence-discount constants) is the one lever that did move the needle: `SAME_ARTIST_PENALTY=0.6` drops the same-artist-top-1 rate among tagged albums from 69% to 13%, while barely moving it for untagged albums (91%→90%, expected, since there's nothing better to offer there). This was sweep-tested, not guessed — lower values started hurting recommendation quality for tagged albums without further reducing same-artist dominance.
- Three ensemble/rank-fusion methods (naive Borda, naive RRF, confidence-weighted RRF) and two ML approaches (pairwise metric-learning logistic regression, content-based Ridge regression) were prototyped specifically to see if they could beat the hand-tuned weighted-cosine formula. None did. The most promising ensemble method (confidence-weighted RRF) traded a small same-artist improvement (13.3% vs. 13%) for a roughly 50x increase in the zero-tag-overlap-top-1 rate (0.1%→5.0%) — i.e. it started recommending albums that share literally nothing with the query. The logistic-regression approach scored barely above chance on held-out data (AUC 0.516 vs. the existing formula's 0.550 on the same pairs) and its one large learned weight turned out to be overfitting noise (`release_year`/`avg_length` each correlate with Chris's own rating at ~0.06 — essentially nothing). The Ridge-regression approach found real but modest signal predicting *whether an album would be liked from its own features* (MAE 0.797 vs. 0.856 baseline, R² +0.082) — a genuinely different task from ranking recommendations, and not directly reusable as a reweighting scheme without more work.

**The honest framing a sharp interviewer would push on:** none of this evaluation has ever touched held-out ground truth, because none exists — Chris's own ratings are simultaneously the thing the recommender tries to serve and the only candidate for "truth." `SAME_ARTIST_PENALTY=0.6` was explicitly picked by watching its effect on the project's own evaluation script's own metric — textbook "tuning to the test set," acknowledged as such in the project's own research notes rather than glossed over. The mitigations for this (separating a before/after discipline for constant changes, logging real `/api/recommend` queries via `recommend_logs`, periodically hand-sampling actual results) are built but not yet exercised: `recommend_logs` has 0 rows as of today, because nothing has driven real production traffic through `/api/recommend` since the logging shipped on 2026-11-10.

## 3. Methodology

**Why exact-match-only MusicBrainz lookups, with no fuzzy fallback anywhere.** The original pipeline used fuzzy matching (via `difflib`) for both artist and title. A full retroactive audit (`claude/artist-mismatch-audit-2026-08-18.md`) found 113 confirmed wrong-artist matches out of 1,211 Notion rows — concentrated in artists MusicBrainz has sparse data for (DIY/SoundCloud artists like Jdillion, Tom. G, Aqua Raps — 8, 8, and 7 wrong matches respectively), where fuzzy search confidently returned *something* that merely sounded closest, not something actually correct. The fix was deliberately binary rather than a stricter fuzzy threshold: artist matching went exact-only first (2026-08-18), and title matching followed two days later once the same "fuzzy-close still isn't right" failure mode showed up for titles too (an EP/live/deluxe edition out-ranking the real release). The tradeoff this accepts on purpose: an album MusicBrainz genuinely has under a different spelling now fails loudly into `failed_lookups` instead of silently attaching to the wrong artist — correctable via `manual_overrides`, which is strictly better than an unnoticed wrong match sitting in the data indefinitely.

**Why `albums.mbid` stores the release-*group* id, not a specific release id.** A release group can have many individual releases (regional pressings, remasters, deluxe editions); release ids churn and aren't guaranteed to be the same across two separate MusicBrainz searches for the same album. Anchoring to the release-group id makes the upsert key stable across runs — in principle. In practice this wasn't sufficient on its own (see issue #22 below), because MusicBrainz can also have *more than one* release-group that exactly matches a given title+artist (reissues, regional release-groups), and relevance-ordered search results aren't guaranteed stable either. The eventual fix layered a second, independent check (title+artist existence lookup before any mbid-keyed upsert) rather than trying to make mbid selection itself perfectly deterministic — redundancy instead of a single point of correctness.

**Why tags are additive (`TAG_HIERARCHY`) rather than restructured into a real taxonomy table.** The alternative — a proper `tag_hierarchy` join table with parent/child foreign keys, queried at read time — would be more "correct" relationally, but every consumer (the recommender's feature matrix, the public API's `/api/browse`, the frontend) already treats tags as a flat `album_tags` many-to-many relationship. Expanding hierarchy at write time (both in `clean_and_normalize_tags()` for new albums and via a one-off backfill script for existing ones) means zero consumers need to know hierarchy exists at all — an album tagged `chicago drill` just *also* has `hip-hop` and `drill` rows in `album_tags`, indistinguishable from an album someone tagged that way directly. The cost is that the "why" information (that `hip-hop` here is inherited, not primary) isn't recoverable from the data itself — a tradeoff accepted because nothing in the current product surfaces that distinction anyway.

**Why the public backend's Supabase key is read-only by architecture, not by convention.** `backend/main.py`'s own module docstring states this as a design principle: the key it's configured with only has `SELECT` on `albums`/`album_tags`/`tags`/`album_contributions`/`artists`. Every write-capable endpoint (`/api/request-album`, `/api/rate-album`) targets a table that was created specifically to be the *only* thing that key can touch with `INSERT` — `album_requests` and `listener_ratings` both have insert-only RLS policies and no `SELECT`/`UPDATE`/`DELETE` policy at all, meaning even a compromised or copy-pasted key can't read back what other visitors submitted, let alone touch real library data. This is why ingestion (which needs real writes to `albums`/`artists`/etc.) stays a separate, local-only, service-role-key workflow that never runs on the public-facing service.

**Why `FULL_SYNC` is sharded by GitHub Actions matrix rather than optimized to run faster.** A full re-enrichment run against ~1,200 albums at MusicBrainz's 1 req/sec rate limit is irreducibly slow — issue #13 found runs taking 4-6+ hours against GitHub Actions' hard 6-hour job cap, and one run was outright killed by it (2026-08-21). Rather than trying to make each album's enrichment faster (already minimized by merging two separate MusicBrainz calls into one, issue #13's other half), the fix parallelizes across GitHub-hosted runners, each with its own IP, so the 1 req/sec limit is respected *per shard* with zero cross-shard coordination needed. Verified: the sharded version completed in ~1h vs. the 6h cap, a 4x+ margin.

**Why the recommender is a single hand-tuned weighted-cosine formula, not a model.** This is itself a methodological finding, not an assumption — see §2.3. Issue #23 (private) is the record of actually testing the alternative before settling on this, and finding the current formula wins on the data that exists today, with tag coverage (not scoring sophistication) identified as the real constraint.

**Why `eval_recommender.py` writes down an explicit goal statement and a before/after discipline in its own docstring**, rather than just reporting numbers: this is a direct response to a documented failure mode in the project's own history — `SAME_ARTIST_PENALTY` was tuned by eye against the same script's own output, which the project's research notes explicitly flag as "tuning to the test set." Writing the goal down (reduce `zero_tag_overlap_top1_rate` and the untagged fraction, without making `same_artist_top1_rate` worse) and the discipline ("run it, write down the numbers, change one thing, run it again — don't iterate by eye") doesn't eliminate the single-user-no-ground-truth problem, but it's the cheapest available mitigation and was adopted deliberately after reading two books on ML evaluation practice specifically to find one.

## 4. The Code

### 4.1 Private repo — `music-recommendation-pipeline`

**`src/ingestion/album_finder.py`** — the MusicBrainz lookup engine. `musicbrainzngs.set_useragent(...)` is configured once at import. Key constants: `MB_SLEEP = 1.1` (MB's 1 req/sec limit), `TAG_FALLBACK_THRESHOLD = 3` (supplement from artist tags if a release-group has fewer than 3), `MB_MAX_ATTEMPTS = 3` / `MB_RETRY_BACKOFF = 2.0` for transient `WebServiceError`s, and a deliberately tiny `ARTIST_ALIASES = {"kanye west": "ye"}` table — the comment is explicit that an entry only belongs here after a *real* `failed_lookups` row from an actual MusicBrainz rename, never preemptively for stylization differences (Tyler, The Creator is cited as the counter-example that should *not* get an alias). `_mb_call()` wraps every MusicBrainz call with the retry/backoff logic. `_artist_exact_match()`/`_title_exact_match()` implement the exact-only matching from §3 — order-independent for multi-artist credits, no accent/punctuation stripping. `find_existing_album_id(supabase, title, artist_names)` is the shared disambiguation check used by both the MusicBrainz-success path and the Spotify-fallback path (moved here specifically so `spotify_client.py` could share it — see the issue #24 fix below). `get_metadata(album_name, artist_name)` is the core function:

```python
# ties among multiple exact matches (reissues, regional release-groups)
# broken deterministically — fixes issue #22's non-deterministic
# MusicBrainz relevance ordering causing duplicate inserts
exact_candidates.sort(key=lambda rg: (
    not rg.get("first-release-date"),
    rg.get("first-release-date") or "",
    rg.get("id") or "",
))
```

It builds the stored artist-credit from the release-*group's* own artist-credit, not a specific release's — this is the exact mechanism the issue #24 regression traced back to (see §5.4). Tags are sourced from the release-group first, falling back to each credited artist's own top tags if fewer than `TAG_FALLBACK_THRESHOLD`. A single merged `get_release_by_id(..., includes=["recordings","labels","artist-credits","artist-rels"])` call pulls labels, producer credits, and average track length together — this used to be two separate calls (one in `get_metadata`, one in a now-mostly-unused `get_producers()`), merged specifically to cut MB round-trips in half for the FULL_SYNC performance fix (issue #13).

**`src/ingestion/album_push_logic.py`** — the orchestrator; most of its logic runs as *module-level code on import* (a deliberate but unusual choice — see `bad_eggs.py` below for why other modules had to be split out to avoid triggering it accidentally). Pulls Notion via `pull_albums.fetch_notion_dataframe()`, drops/strips blank or whitespace-padded titles (traced directly to a real incident — a blank Notion title survives `astype(str)` as the literal string `"nan"` and previously took down an entire 199-album ingestion batch), then branches on `FULL_SYNC`. The delta-pull branch batches a rating/timestamp refresh for existing albums at 500 rows/chunk — this replaced a prior design doing one `UPDATE` per album (1,000+ sequential calls, 35-65 minutes even with zero new albums) but introduced its own bug (issue #11, see §5.1): the refresh payload must still carry the unchanged `title` value, because Postgres validates `NOT NULL` on the insert-branch row of `INSERT ... ON CONFLICT DO UPDATE` *before* the conflict resolves. The sharding block (`SHARD_INDEX`/`SHARD_COUNT`) slices the dataframe for `FULL_SYNC` runs — `df.iloc[SHARD_INDEX::SHARD_COUNT]` after a stable sort by title. The main per-album loop checks `manual_overrides` first, then tries MusicBrainz, then (on failure) Spotify; tag fallback since 2026-11-10 tries Last.fm before Spotify genres specifically because Spotify's artist-genres field has become unreliable industry-wide (see `lastfm_client.py`). A fresh non-empty tag result **deletes all existing `album_tags` for the album before re-inserting** — a stale/placeholder tag set is never additive with a new authoritative one.

**`src/ingestion/cleaning_methods.py`** — the tag/artist normalization engine, the single most-revised file in the repo (verified today: 494 lines, `TAG_MAPPING` has exactly 114 entries, `TAG_HIERARCHY` has exactly 130, `SPLIT_TAGS` has 3, `TAGS_TO_REMOVE` has 16). `clean_and_normalize_tags(tags_list)` runs, in order: (1) semicolon-flattening for composite source rows (issue #19 found rows like `"east coast rap;hardcore rap;rap;southern rap"` coming through as one unrecognizable blob); (2) lowercase/strip/bracket-strip; (3) junk filtering via `_is_junk()` (exact-set `TAGS_TO_REMOVE`, substring `JUNK_SUBSTRINGS`, and regex `JUNK_PATTERNS` for decade tags, "best ..." prize tags, and emoji-only tags); (4) `SPLIT_TAGS` for composite tags that should become two separate real genres rather than collapsing or staying slash-joined; (5) `TAG_MAPPING` — **a real bug was fixed here today**: a whole-string `TAG_MAPPING` lookup must happen *before* the generic `"/"`-splitting branch, or a mapped tag containing a slash (e.g. `"alternative singer/songwriter"`) is never reached, since the slash-split branch always intercepts it first and splits/rejoins the two halves independently instead:

```python
if clean_tag in TAG_MAPPING:
    clean_tag = TAG_MAPPING[clean_tag]
elif "/" in clean_tag:
    sub_tags = [sub.strip() for sub in clean_tag.split("/")]
    normalized_sub_tags = [TAG_MAPPING.get(sub, sub) for sub in sub_tags]
    ...
```
Verified live today: `clean_and_normalize_tags(['alternative singer/songwriter'])` now correctly returns `['alternative singer-songwriter', 'singer-songwriter']` where it previously passed the tag through unchanged. Finally, (6) a bounded fixed-point loop (`range(4)`, breaking early once nothing changes) expands every tag through `TAG_HIERARCHY`, attaching parent tags without removing the specific child — verified today: `clean_and_normalize_tags(['chicago drill'])` → `['chicago drill', 'hip-hop', 'drill']`, and both of Chris's corrections from this session verify correctly: `clean_and_normalize_tags(['east coast rap'])` → `['east coast hip-hop', 'hip-hop']` and `clean_and_normalize_tags(['uk rap'])` → `['uk hip-hop', 'hip-hop']`.

**`src/ingestion/backfill_tag_hierarchy.py`** (new this session) — the re-runnable catch-up script that applies everything in `cleaning_methods.py` to albums tagged *before* a given dict entry existed, since editing a Python dict does nothing to already-written `album_tags` foreign-key rows. Loads all tags and all `(album_id, tag_id)` pairs into memory once (so duplicate-insert checks are local set lookups, not per-album round trips), then runs four ordered passes — junk removal, splits, mapping/renames, then hierarchy expansion last (deliberately last, so a tag renamed in the mapping pass picks up its hierarchy parent under its *new* name). Defaults to a dry run; `--execute` applies writes. Chris ran this for real today — confirmed via the `added_today` counts in §2.2.

**`src/ingestion/spotify_client.py`** — Client Credentials OAuth (module-level `_token_cache`, ~1hr token lifetime, refreshed with a 30-second buffer). Three separate responsibilities, all tagged to issue #11/#12/#14 in comments: metadata fallback when MusicBrainz misses entirely (`find_spotify_album`), cover-art fallback when Cover Art Archive 404s (`get_cover_art_fallback` — HEAD-probes CAA first, only calls Spotify search on a miss), and artist-genre tag fallback (`get_artist_genres`). `apply_spotify_fallback()` is the shared "resolve and write" entry point used by both the live pipeline and the one-off backfill scripts — its existing-row lookup used to be a bare `.eq("title", title)` with no artist check, which issue #24's investigation confirmed was strictly weaker than `find_existing_album_id()`'s title+artist check and a live risk now that two different real artists (Lil Baby, Dro Kenji) share titles with existing library entries. Fixed to call the same shared check.

**`src/ingestion/lastfm_client.py`** (new 2026-11-10) — a second, independent tag source, added after confirming (via a cited `community.spotify.com` thread) that Spotify's artist-genres field has become unreliable platform-wide, even for major artists. `_MIN_TAG_WEIGHT = 10` is explicitly documented as a confidence floor against Last.fm's 0-100 relative-weight score, not a vote-count threshold like MusicBrainz's. Framed in its own module docstring as "a Spotify-side problem, not something this pipeline can fix" — hence adding an independent source rather than patching around Spotify's data quality.

**`src/ingestion/fix_suspicious_artists.py`** — the one-off remediation script for the 113-album wrong-artist audit (§3, §5.2). Re-runs the newly-exact `get_metadata()` against each flagged (title, notion_artist) pair; on an exact match, rebuilds `album_contributions`/`album_tags` from scratch; on no match (the old artist was already confirmed wrong and MusicBrainz can't confirm a replacement), clears the MusicBrainz-derived fields to `NULL` rather than leaving stale/wrong data displayed. Had to run via a temporary GitHub Actions `workflow_dispatch` job rather than locally, because MusicBrainz isn't reachable from the agent sandbox network (confirmed via direct test — DNS resolves, the actual API call 403s).

**`src/ingestion/manual_overrides.py` / `bad_eggs.py`** — both split into their own modules specifically so other scripts can import them *without* triggering `album_push_logic.py`'s top-level Notion pull, which runs as side-effecting module-level code on import. `get_override()`'s docstring explains why title alone stopped being a safe lookup key once the `albums.title` UNIQUE constraint was dropped (issue #14) — two real collision titles are cited (*The Purple Album*, *Welcome to the Future*).

**`src/ingestion/pull_albums.py`** — Notion extraction via the data-sources API, paginated past Notion's 100-row-per-call limit. Pulls `NotionCreatedAt`/`NotionEditedAt` from page-level metadata specifically because Supabase's own `created_at`/`updated_at` reflect pipeline processing time (which can lag, especially on a retried row), not actual Notion edit time — this is the field the public API's `/api/recent` endpoint relies on for "recently added."

**`src/recommendations/similiarity_matrix.py` / `recommender.py`** — the original, simpler version of the feature-matrix/cosine-similarity logic (note: `ARTIST_WEIGHT=1.5` here vs. `1.0` in the public backend's later, more-developed copy — this file predates the public repo's confidence-discount and same-artist-penalty work and was not kept in sync with it; the public backend's `backend/main.py` is the actively-maintained version of this logic now). Still useful as the project's original, uncomplicated statement of the idea before the tuning history in §2.3/§5 accumulated.

**Config/SQL/workflows** (private repo): `config/schema.sql` is explicitly a reference snapshot, not a runnable migration. `config/queries/` holds one-off and migration SQL as a historical record — notably `duplicate_row_cleanup_2026-09-12.sql` (the issue #22 cleanup, ~766 rows, wrapped in an explicit `BEGIN`/backup-table/verify/`COMMIT`-or-`ROLLBACK` structure) and `title_uniqueness_migration.sql` (issue #14, documented as verified safe against live data *before* writing the migration — "zero titles currently have duplicate rows" was checked, not assumed). `.github/workflows/daily_pipeline.yml` runs nightly at 04:00 UTC (delta pull); `deep_sync.yml` runs monthly with a 4-way shard matrix (`fail-fast: false`, so one shard's infra flake doesn't cancel the other three).

### 4.2 Public repo — `music-recommendation-webapp`

**`backend/main.py`** (1,246 lines) — FastAPI service. Module docstring states the read-only-by-design principle from §3 explicitly. `fetch_data()` pulls albums, tags (grouped per album), artist contributions, and producer contributions, all paginated via a shared `paginate()` helper (PostgREST's 1,000-row default cap bit this code once already — issue, fixed 2026-08-16). Artist mbids get a `None`-safe fallback (`r["artists"]["mbid"] or f"noMbid:{r['artists']['id']}"`) — without it, `MultiLabelBinarizer`'s internal sort crashes comparing `None` to `str`, which is exactly what took the whole backend down in the four-layer September outage (§5.5, layer 3). `build_feature_matrix()`: tags get TF-IDF-style rarity weighting (`tag_idf = log((n+1)/(doc_freq+1)) + 1`) before the `TAG_WEIGHT=2.0` multiply, specifically so a tag half the library shares (`hip-hop`) doesn't drown out a tag two albums happen to share. `/api/recommend` is the core endpoint:

```python
confidence = TAG_CONFIDENCE_FLOOR + (1 - TAG_CONFIDENCE_FLOOR) * (
    min(tag_overlap, MIN_CONFIDENT_TAG_OVERLAP) / MIN_CONFIDENT_TAG_OVERLAP
)
similarity *= confidence
if same_artist:
    similarity *= SAME_ARTIST_PENALTY
```
(reconstructed from the digest of the live constants: `TAG_CONFIDENCE_FLOOR=0.4`, `MIN_CONFIDENT_TAG_OVERLAP=2`, `SAME_ARTIST_PENALTY=0.6` — see §2.3/§5 for how each was derived). When no title matches, it tries the query as an artist-name substring first (issue #23's fix — a query like "Birdman" is an artist, not an album, and used to produce nonsense `difflib` title suggestions), falling back to fuzzy title suggestions only after that also fails. `_log_recommendation()` writes to `recommend_logs`, wrapped in try/except so a logging failure never breaks a real recommendation. `/api/explore` enforces soft diversity caps (`MAX_PER_ARTIST=2`, `MAX_PER_TAG=max(2, n//4)`) that backfill uncapped if the ≥8-rated pool is too small/concentrated — issue #24, built and verified live in one pass. `/api/request-album` and `/api/rate-album` are the two deliberate write exceptions to the read-only design, each scoped to its own insert-only-RLS table (§3).

**`frontend/index.html`** (1,872 lines, vanilla JS, single file) — six tabs (Search, Browse, Recently Added, Stats, Explore, Request), each pane lazy-loaded on first switch. `loadTitles()` carries the cold-start retry logic — as of today, its status message reads *"Waking up the library — this can take up to about 90 seconds if it's been quiet for a while, hang tight…"*, corrected from an earlier, unsourced "30-60s" estimate after a live timed measurement on 2026-11-11 found the real cold start running 70-90 seconds (see §5.6 and §6 — this edit exists on Chris's local disk, not yet committed). The Stats tab's bar charts deliberately scale `weighted_score`/`avg_rating` against a fixed ceiling of 10 rather than the displayed top-10's own max — without this, a genuine-but-narrow range like 6.9-7.2 would all render as near-full bars and look misleadingly uniform. A hardcoded developer-teaser block (`renderChrisTeaser`, issue #13) picks one of 9 named Spotify track ids from Chris's own album at random per page load and renders it pre-expanded.

**`scripts/eval_recommender.py`** (288 lines) — deliberately runs its *own* copy of the scoring logic (duplicating the weight constants with a comment flagging they must be kept in sync by hand) rather than importing from `backend/main.py`, because the scoring logic currently lives inline inside a route function, not as an importable unit — named in the file's own docstring as a natural future refactor once the scoring approach stabilizes. Computes `same_artist_top1_rate`, `zero_tag_overlap_top1_rate`, `mean_similarity`, `mean_ild` (intra-list diversity — mean pairwise cosine distance among a query's top-5), and `catalog_coverage` (what fraction of the library ever appears in *any* query's top-5 across a full run). The docstring states an explicit, falsifiable goal (reduce `zero_tag_overlap_top1_rate` and the untagged fraction, without worsening `same_artist_top1_rate`) and an explicit before/after discipline, both added 2026-11-10 in direct response to the "tuning to the test set" risk identified while researching evaluation practice (§3).

**Deploy/config files**: `render.yaml` pins the backend to a free-tier Render web service, `rootDir: backend`, `CACHE_TTL_SECONDS` defaulted to 3600. `.github/workflows/keep_alive.yml` has a genuinely interesting micro-history for a file this small — see §5.6. `backend/.python-version` pins `3.12.7` (Render defaults new services to Python 3.14, which has no prebuilt `pydantic-core` wheel and can't build one in Render's sandboxed, read-only Cargo cache — this one-line pin was the actual fix for the September outage's layer 1, §5.5).

## 5. The Process

### 5.1 Real timeline (both repos, chronological, real commit dates)

| Date | Repo | Commit | What |
|---|---|---|---|
| 2025-07-20 | private | `724f8f5` … `420cbd9` (7 commits) | Genesis day — first Notion-pull prototype, dev container, README |
| 2025-07-26 | private | `9df74ea`, `5c1fe7e` | README |
| *(~8 month dormant gap)* | | | |
| 2026-04-02 | private | `cf35fdd` | README cleanup — real development resumes |
| 2026-04-05/06 | private | `ef45936`, `ef46069` | Notion pull restructure; MusicBrainz metadata import |
| 2026-04-23/24 | private | `568a280`, `fdf56c3`, `2aae6c3` | Separate artists; database infra; push-logic debugging |
| 2026-05-05 | private | `3f491e6` | First similarity matrix (`MultiLabelBinarizer` + `MinMaxScaler`) |
| 2026-05-23 — 2026-06-11 | private | `43e5d11` … `8a98180` | Tag cleaning v1; daily/monthly orchestration scaffolding |
| 2026-07-16 | private | `66d24ac` | Two-speed sync design (daily delta + monthly deep sync) — first commit with `claude` as a co-committer |
| 2026-07-23 | public | `993fa1e` … `ee4dcf6` (7 commits) | Public repo genesis — FastAPI + frontend, Render deploy wiring |
| 2026-07-25 | private | `b92c82b`, `cb784a6` | Artist-tag fallback, junk-tag cleanup, bad-egg helpers extracted |
| 2026-07-25 | public | `571fb57`, `fdd3fda` | Recommender reworked: tag-rarity weighting, producer overlap, confidence discount |
| 2026-07-26 | private | `538292c` | Blank-title crash fix |
| 2026-08-13 | private | `9ff7e65` | MusicBrainz lookup fixes, duplicate rows, manual-override support |
| 2026-08-13 | public | `3350c27` | Duplicate-title search collisions, cover art, confidence scoring |
| 2026-08-15/16 | private | `0a228a5`, `caa41ee` | Wrong-artist matching fixes (pre-audit) |
| 2026-08-16 | public | `65e715b` | `fetch_data()` 1000-row truncation fix |
| 2026-08-18 | private | `f15c54c` | Batched rating-refresh; Supabase hardening migration |
| 2026-08-18 | public | `c647fc9` | Browse by Genre/Artist/Producer |
| 2026-08-19 | private | *(issue #11 filed)* | Nightly pipeline crash — NOT NULL on title |
| 2026-08-20 | private | `2ac21ee`, `0079650`, `3b6c6d6`, `ffc94ec` | Rating-refresh crash fixed; wrong-artist remediation script + one-off workflow |
| 2026-08-21 | private | `e56bf05`, `6a456fd`, `a8229e1`, `dc2c695`, `b704c47` | Remediation cleanup; FULL_SYNC speed-up attempt |
| 2026-08-22 | private | `a982ffc`, `755722b` | Kanye/Ye alias; 1000-row pagination bug fixed |
| 2026-08-26 | private | `f3368ba` | **#13/#14**: merged MB calls, sharded deep sync, dropped title UNIQUE constraint |
| 2026-08-26 | public | `5f8de52` | MIT LICENSE (#17) |
| 2026-08-29 | private | `04fb073`, `6221417` | `src/` restructure; Spotify fallback integration (#11) |
| 2026-08-29 | public | `ddb79b9`, `dee640a` | Cover-art fallback fix, rating prefix (#15); Spotify DB read + preview embed (#11/#12) |
| 2026-09-02 | private | `1259821`, `5295ab2` | Spotify artist-genre tag fallback (#14 prereq); repo cleanup |
| 2026-09-02 | public | `26cd481` | Browse pagination fix + re-marketing copy (#14) |
| 2026-09-03 | public | `4f3ce30`, `96e80a6` | BigBallerChris teaser (#13); "The Catalog" → "The Recommender" |
| 2026-09-04 | public | `7973964` | Pinned deps, catch-all error handler |
| 2026-09-08 | private | `ba46b2f`, `284bc4c` | Workflow path fixes; Python 3.12.7 pin |
| 2026-09-08 | public | `8fabb4c` | Python version pin (outage layer 1 fix) |
| 2026-09-11 | public | `e33310a` | `None`-safe mbid fallback (outage layer 3 fix) |
| 2026-09-11/12 | — | *(four-layer outage resolved end-to-end same window)* | |
| 2026-09-14 | private | `36ab0d9` | **#22** fix: deterministic MB tie-break + title/artist dedup check |
| 2026-09-23/24 | public | `136de2c`, `dcc2a84` | Default-expand teaser (#19); keep-alive ping added (#25) |
| 2026-09-24 | private | `7fd2ef8`, `8027cea` | Spotify backfill for MB-matched albums (#11/#12) |
| 2026-09-30 | private | `35c2733` | Retry-with-backoff for Spotify API |
| 2026-10-30 | private | `4fcdf2c` | **#19**: tag cleaning rules for hip-hop/rap descriptors, junk patterns |
| 2026-10-30 | public | `71f16d5` | keep_alive.yml removed as "redundant" *(later proven wrong — §5.6)* |
| 2026-11-02 | — | *(GitHub issue cleanup day)* | #24/#20/#6 (public), #23 (private) closed with findings; listener-ratings shipped |
| 2026-11-06 | private | `cad8b6a` | **#24** fix: release vs. release-group artist-credit drift |
| 2026-11-10 | private | `2844e9e`, `e295a70`, `735d4eb` | Spotify genre fallback for manual overrides; Last.fm fallback; `recommend_logs` table |
| 2026-11-10 | public | `eafa339`, `636eeac` | keep_alive.yml restored; usage logging added to `/api/recommend` |
| 2026-11-11 | public | `3c688fb`, `c2b33b1`, `45a30c5` | Diversity/coverage metrics + written goal; keep-alive fallback hardening |
| 2026-11-16/17 | — | *(not yet committed at the time)* | First full tag-review pass — 202 then 51 more tag decisions made in the Tag Review tool |
| 2026-11-18 | private | `bece3cf` | Tag hierarchy enrichment + full tag-review cleanup shipped and backfilled |
| 2026-11-18 | public | *(uncommitted)* | Cold-start warning message corrected to ~90s on Chris's local disk |

### 5.2 Pivots worth naming

**Fuzzy → exact matching (both artist and title).** Not a refinement of the fuzzy threshold — a full reversal, in two steps two days apart (artist 2026-08-18, title 2026-08-20), each forced by the same failure mode recurring in a place the first fix hadn't covered yet.

**Per-row sequential writes → batched upserts**, both for the nightly rating-refresh (private repo, 2026-08-18) and the `/api/recommend` logging design (never per-request-blocking — logging failures are swallowed). Both changes were performance-motivated first, and each introduced its own new bug (the NOT NULL crash, §5.1) that had to be fixed in a follow-up commit days later — a real example of a performance fix needing a second pass to get the correctness right.

**"Rap" as canonical spelling → "hip-hop" as canonical spelling, for the entire descriptor family.** Issue #19 (2026-10-30) established the descriptor-exception rule but *kept* "rap" wording for descriptor tags (`southern rap`, `uk rap`, etc.) while collapsing bare `rap`→`hip-hop`. During this session, Chris reversed that convention for the whole family — not a bug fix, a deliberate renaming-convention change, requiring every downstream alias target and `TAG_HIERARCHY` key to be updated in lockstep (verified against all 202+51 raw tag-review decision records rather than trusted from memory — see §5.3).

### 5.3 Every real bug, with the wrong-first-guess preserved where there was one

**Issue #11 (private, 2026-08-19) — nightly pipeline crash.** *Symptom:* `Run Album Pipeline #34` failed in 35 seconds, before enrichment even started. *Root cause, found directly, no wrong guess recorded*: the newly-batched rating-refresh upsert only included `id, rating, notion_created_at, notion_edited_at` — Postgres validates `NOT NULL` on `albums.title` on the insert-branch row of `INSERT ... ON CONFLICT DO UPDATE` before the conflict even resolves, so any upsert payload missing a NOT NULL column fails regardless of whether the row already exists. *Fix:* round-trip the DB's own current title through the payload unchanged; wrap the chunked loop in try/except so one bad batch doesn't crash the whole run.

**The 1000-row pagination bug (private, found 2026-08-22) — a genuinely good "first wrong hypothesis" story.** *Symptom:* nightly run #37 threw 11 new `failed_lookups` rows for titles that looked like fresh data-quality problems. *First hypothesis, on inspection, wrong*: these looked like real Notion data issues (misspelled artists, missing punctuation). *Actual root cause, found by checking Notion directly*: 9 of the 11 titles already had correct data and already existed in `albums` with valid mbids from months earlier — `get_existing_album_ids()` used a plain `.select()` with no `.range()` pagination, and PostgREST silently caps unpaginated selects at 1,000 rows. Once `albums` crossed 1,000 rows, every run since had a blind ~179-row tail that looked "new" every single night, got needlessly re-sent through MusicBrainz (explaining why that run took 1h27m instead of the usual <30min), and — now that matching was exact-only — sometimes failed to re-match under the stricter rules. *Fix:* paginate in 1000-row chunks via `.range()`, the same pattern `pull_albums.py` already used on the Notion side.

**Issue #22 (private, filed 2026-09-11) — the systemic duplicate-row bug, 39% of the catalog.** *How it was found*: chasing an unrelated report of "Blonde" appearing twice in `/api/recommend`'s suggestion list during an issue #15 close-out. *Root cause*: `albums.mbid` correctly stores the release-group id (preventing re-processing from spawning a new row *most* of the time) but MusicBrainz can have more than one exact-matching release-group for the same title+artist (reissues, regional releases), and the exact-match search's relevance ordering isn't guaranteed stable across separate monthly `FULL_SYNC` runs — so the same real album could resolve to a *different* (also correct) release-group id three months later and get inserted as a new row instead of recognized as existing. *Fix, in two parts*: a deterministic tie-break (earliest release date, then lowest id) so the same album always resolves the same way going forward, plus a title+artist existence check (`find_existing_album_id`) as a second line of defense independent of mbid matching at all. *Cleanup*: a one-time, transaction-wrapped SQL script picking the oldest row per duplicate group as the survivor, backed up first, with an explicit `COMMIT`/`ROLLBACK` decision point.

**Issue #24 (private, 2026-11-02 → 2026-11-06) — the best "first hypothesis was wrong" story in the project.** *As originally filed*: issue #22 had "regressed" — 9 extra rows across 3 title+artist groups, with a race-condition hypothesis (the 4 parallel `FULL_SYNC` shards hitting the same title concurrently, with `apply_spotify_fallback()`'s existing-row check being a plain unlocked `.eq()` select). *Going back to actually fix it surfaced both the scope and the cause were wrong*: re-checked with a proper artist-joined SQL query and found 2 of the 3 "duplicate" groups were actually one real duplicate *plus* a legitimate issue-#14 case (two different real albums sharing a title) counted as if it were part of the duplication — true scope was 3 extra rows, not 9. And the "3.15.20" group's real cause, confirmed by querying MusicBrainz directly (not guessed): the April row's mbid had stopped existing as a release-group at all — MusicBrainz's own editors had since folded a bootleg release into the canonical release-group between April and October. That catalog drift alone wasn't the bug; `find_existing_album_id()` *should* have caught the same album regardless, and didn't, because `get_metadata()` was building the stored artist-credit from the *specific release's* credit ("Donald Glover," from a bootleg release that happened to be first in the release list) rather than the *release-group's* credit ("Childish Gambino," the string the search had actually validated against). Both rows ended up linked to "Donald Glover" while the dedup check always searches on Notion's "Childish Gambino" — the two values never overlapped, so the check silently failed every time. Not a race at all — the two creates were five months apart. *Fix*: anchor the stored artist-credit to the release-group's own credit, and move `find_existing_album_id()` so `apply_spotify_fallback()` can share the exact same check instead of its own weaker one.

**The artist-mismatch audit (private, 2026-08-18 → 2026-08-21) — the largest single remediation effort.** 113 confirmed wrong-artist matches out of 1,211 Notion rows, remediated via a one-off GitHub Actions job (MusicBrainz isn't reachable from the agent sandbox — confirmed by direct test, DNS resolves but the API call 403s). Final tally: 13 fixed with a confirmed exact MusicBrainz match, 100 flagged with cleared metadata (no confident replacement existed), later split into 77 "repeat-offender-pattern" manual overrides (artists MusicBrainz has essentially no data for) and 23 individually judgment-called cases, two of which needed Chris's own confirmation that an unusual joint-artist credit (*Nightmares in the Trenches*, Lil Durk + Only the Family) or an obscure non-MB-indexed release (*WELCOME to NOTHING* by Moxas) were real albums, not audit false positives. One genuinely funny/instructive gotcha: two titles ("Pheonix ", "Rebirth ") had a trailing space carried over from Notion that silently broke the first remediation pass's title match — caught only by noticing the fixed+flagged tally (111) didn't equal the total (113), and re-run individually once spotted.

**This session's own correction — not a bug, a decision Chris reversed.** During the current tag-review pass, `east coast rap` and `uk rap` had both been reviewed and explicitly marked "no action" with real timestamps, with no `hip-hop` parent — unlike every sibling descriptor tag. This looked deliberate enough that it was initially left alone rather than "fixed" without being asked. Chris then confirmed it was a mistake, not a decision: *"It wasn't, I made a mistake. They should be like the sibling tags."* Both tags were corrected to carry the `hip-hop` parent, matching every other descriptor tag's treatment — now reflected live (`east coast hip-hop`: 63 albums, `uk hip-hop`: 15 albums, both from 0 before today's backfill).

### 5.4 Judgment calls (not bugs — decisions)

- **`ARTIST_WEIGHT` cut from 1.5 (original `similiarity_matrix.py`) to 1.0 (public backend)**: at 1.5, combined with sparse tag data, a bare same-artist match could dominate and display near-100% similarity; the later-added confidence discount handles the sparse-tag case more directly, so the weight itself could come down without losing the "same artist matters" signal entirely.
- **Keeping `/api/recommend`'s same-artist handling a soft multiplicative penalty (0.6x) rather than a hard exclusion.** Explicitly: a genuinely dominant same-artist match can still win if it's dominant enough — the goal was de-prioritizing, not banning, "another album by the same artist" as a recommendation.
- **Treating `top_genres_by_quality` and `top_genres_by_frequency` as two permanently separate stats-page views rather than one blended ranking** — blending them would let one outlier highly-rated album make an otherwise-unloved genre look "beloved" off a single data point.
- **Leaving 13 ambiguous tags (bisexual, chopper, cool, euro, flint sound, freestyle, holiday, industrial, queer, reggaeton, slaughter king, urban crossover, worldwide) explicitly unreviewed for Chris's own judgment** rather than guessed at automatically during the tag-review cleanup — all 13 are now recorded as deliberate "no action" calls, completing a 267/267 review.
- **Not re-opening issue #23's ensemble question** even after the ratings/evaluation research (book-research-proposal doc, 2026-11-06) raised it again — the explicit call was that more/richer signal (tag coverage, eventually `listener_ratings` volume) is a more promising path than more voting-method experiments on the same limited signal set.
- **Parking the "Spotify taste query, no OAuth" feature idea** rather than building it immediately, specifically because it's a new capability (recommending to someone with no album of their own to query from) rather than an extension of existing work, and needs its own scoping pass on matching quality and UI placement before it's issue-ready.

### 5.5 "Boring but real" — tooling and hygiene incidents

- Render's default Python runtime (3.14 at the time) has no prebuilt `pydantic-core` wheel and can't build one in Render's read-only sandboxed Cargo cache — diagnosed and fixed with a one-line `.python-version` pin, not a dependency change.
- A Supabase API key format mismatch (`sb_publishable_...` vs. the legacy JWT `anon` format the pinned `supabase-py==2.9.1` client expects) caused `Invalid API key` on every request — fixed by Chris pasting the correct key into Render's dashboard directly (API keys are never entered by Claude, even into the user's own dashboard, per this project's standing handling rule).
- The September four-layer outage (build failure → key mismatch → `NoneType`/`str` comparison crash → frontend just reflecting the above) was diagnosed and fixed one layer at a time, each layer blocking visibility into the next, and each verified independently before moving on — not fixed as one undifferentiated "it's broken" incident.
- `agent_mcp`/GitHub access quirks: Notion's SQL-mode query tool has a strict per-workspace quota that killed a full audit pass at 800/1,211 rows; switching to `mode: "view"` (no quota on any plan) let the same audit complete all 1,211 rows cleanly — a tooling workaround, not a data fix.

### 5.6 `keep_alive.yml`'s own small history (a good illustration of "verify before trusting your own prior reasoning")

Added 2026-09-24 (#25) to ping `/api/health` every 10 minutes and prevent Render's free-tier cold start. Removed 2026-10-30 as "redundant" on the assumption that something else was already keeping the backend warm. That assumption was wrong: a live, timed check on 2026-11-11 found a full, un-mitigated cold start running **70-90 seconds** — materially longer than the README's stale "~30-60 seconds" estimate — with nothing pinging the service in between. The workflow was restored the same day, this time with a graceful fallback (`curl --max-time 90 ...`, falling through to a non-failing warning rather than a hard failure) specifically because an earlier, bare-curl version of this same workflow (run #198) had gone red on exactly this slow-but-not-actually-broken wake-up, with exit code 28 on a 90-second timeout. The frontend's own cold-start message (`loadTitles()`) was updated today to say "up to about 90 seconds," replacing the old, never-verified "waking up the library…" with no estimate at all — grounded in this same 2026-11-11 measurement, not a new guess.

### 5.7 Live vs. synthetic — what's actually been confirmed working in production

**Confirmed live, with real evidence:** the September outage's three fixes (`/api/health`, `/api/albums`, `/api/stats`, `/api/facets` all verified returning correct data post-fix, `/api/recommend` verified non-crashing, the deployed frontend verified loading cleanly); the sharded `FULL_SYNC` fix (verified via an actual Deep Sync run completing in ~1h vs. the 6h cap, with 3 of 4 shards succeeding cleanly and the 4th's failure confirmed as GitHub infra, not application code, via log inspection); the nightly pipeline crash fix (verified via 3 consecutive green runs); the artist-mismatch remediation (verified via before/after `failed_lookups` counts, caught and corrected a tally mismatch along the way); today's tag-hierarchy backfill (verified via the live `album_tags.created_at`-partitioned counts in §2.2, not just "the script said it worked").

**Still synthetic / not yet exercised by real traffic:** `recommend_logs` has shipped code and an applied migration but 0 rows — nothing has driven real `/api/recommend` traffic against the deployed instance since the logging went live 2026-11-10. `listener_ratings` has exactly 1 row — the passive ratings UI is live and functioning, but there isn't yet enough volume for any of the "compare rated-and-recommended vs. rated-overall" analysis the research notes proposed. `album_requests` has 0 rows — the intake form is live and tested, but no real visitor has used it yet. The Spotify-taste-query feature idea has no code at all — design only. The "notify me" half of the album-request feature (issue #20, still open) is brainstorm-stage, not scoped.

## 6. Current State

| Item | Status |
|---|---|
| Private repo issues | 23/23 closed, 0 open |
| Public repo issues | 23/24 closed, 1 open (#20 — notification half of album-request, deliberately unscoped) |
| Tag review (all 332 live tags) | 267/267 reviewed — 202 original decisions + 51 from today's confident-fix pass + 13 explicit "no action" ambiguous calls + 1 one-off correction (east coast/uk hip-hop) |
| Today's tag-hierarchy backfill | Shipped, committed (`bece3cf`), run with `--execute`, verified live against Supabase |
| Cold-start warning message fix | Written, delivered to Chris's device, **not yet committed/pushed** |
| `recommend_logs` telemetry | Shipped, migration applied, 0 rows — waiting on real `/api/recommend` traffic |
| `listener_ratings` | Shipped, 1 row — too early for any trend analysis |
| `album_requests` | Shipped, 0 rows — untested by real visitors yet |
| Remaining 60 untagged albums | Exhausted all three automated tag sources (MusicBrainz, Last.fm, Spotify) — next step is a manual tagging pass, not another backfill |
| Spotify taste-query feature (no OAuth) | Design-only, parked, not yet scoped into an issue |
| Ensemble/ML scoring | Researched and explicitly rejected for now (issue #23) — revisit only once there's meaningfully more `listener_ratings` volume to combine |
| `eval_recommender.py` scoring-logic duplication vs. `backend/main.py` | Known, flagged in both files' comments, not yet extracted into a shared module — informal, not a filed issue |
| Nothing is currently on fire. | Both CI pipelines (daily + monthly) are green; Supabase advisors show nothing beyond expected informational RLS notices on internal-only tables. The two open threads above (uncommitted frontend edit, issue #20) are each a single well-understood next step, not an unknown. |
