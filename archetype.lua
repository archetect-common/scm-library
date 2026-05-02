-- scm-library standalone / one-shot entry point.
--
-- Parents wanting the two-phase API (prompt early, render, finalize
-- late) should depend on this archetype with `library: true` and use
-- `require("scm").prompt(ctx)` / `.finalize(ctx)` directly — see the
-- README. This script is what runs when scm-library is invoked
-- directly (`archetect render scm-library`) or via plain
-- `catalog.render("scm", ctx)` without `library: true`.
--
-- `require("lib")` resolves to `lib/init.lua` via the archetype root
-- on package.path (see docs/plans/self-requirable-lib.md). Consumers
-- that mount with `library: true` see the same module as
-- `require("scm")` (or whatever catalog map key they chose).

local context = Context.new()
require("lib").run(context)
return context
