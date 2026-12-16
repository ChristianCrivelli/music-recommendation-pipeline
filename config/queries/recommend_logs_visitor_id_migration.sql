-- claude/beyond-accuracy-metrics-proposal-2026-12-14.md, item 7: adds the
-- one column that was blocking Trust, the session-based half of Diversity,
-- and part of Novelty from being measurable at all, by giving
-- recommend_logs the same visitor identity listener_ratings already has.
--
-- Nullable and backfilled with nothing — rows written before this column
-- existed stay NULL, which is correct (there's no real visitor_id to
-- recover for them, and this logging table has 0 rows as of 2026-12-16
-- anyway, so there's nothing to backfill in practice either way).
--
-- Once this is applied, a query that joins recommend_logs.visitor_id to
-- listener_ratings.visitor_id can finally ask "did a visitor who got THIS
-- specific recommendation later rate the album it recommended" -- the
-- exact join the book-research-proposal doc's eval framework and the
-- beyond-accuracy proposal's Trust/Serendipity/Novelty sections both
-- needed and didn't have.
--
-- No RLS/policy change needed -- recommend_logs is already insert-only
-- from the public-facing key (see recommend_logs_migration.sql), and a
-- new nullable column doesn't change that.

ALTER TABLE public.recommend_logs
  ADD COLUMN IF NOT EXISTS visitor_id text;

COMMENT ON COLUMN public.recommend_logs.visitor_id IS 'Same client-generated localStorage id listener_ratings.visitor_id uses (see frontend/index.html getVisitorId()) -- lets a recommendation be joined to whether that same visitor later rated the album it recommended. NULL for rows logged before this column existed, and optional going forward since /api/recommend works fine without a visitor_id (the frontend always sends one, but nothing requires it).';
