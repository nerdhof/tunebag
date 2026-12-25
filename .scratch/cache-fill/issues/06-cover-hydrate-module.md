# 06: Cover hydrate module

**What to build:** Cover image bytes still hydrate (peer pull then origin) as today, but ownership is a Cover hydrate module kicked at the end of a Cache fill pass. Origin URL fallback helpers stay where they are. Cache fill no longer owns cover ensure / artist cover hydrate. CONTEXT.md gains a positive Cover hydrate glossary bullet and Cache fill’s “not Cover hydrate” points at it. No ADR unless Event-log covers are later debated.

**Blocked by:** 04 — Fill plan module

**Status:** ready-for-agent

- [ ] Cover hydrate module owns peer+origin cover ensure / artist covers / pass-end hydrate
- [ ] Cache fill pass only kicks Cover hydrate; Metered audio policy stays on Cache fill
- [ ] Origin cover URL helpers remain a separate adapter used by Cover hydrate
- [ ] CONTEXT.md: positive Cover hydrate bullet; Cache fill bullet tightened
- [ ] Cover hydrate behavior covered without regressing fill policy tests

## Comments

- Architecture deepen candidate 2c. Parallel with 05 once 04 is done.
