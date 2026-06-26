-- scm-library main module.
--
-- Consumers that mount this archetype with `library: true` under a
-- catalog key (conventionally `scm`) reach this module via
-- `require("scm")`. The archetype's own shim script reaches it via
-- `require("lib")` — the archetype root is on package.path with a
-- `?/init.lua` pattern, so the directory name (`lib`) maps to the
-- module. See docs/plans/self-requirable-lib.md.
--
-- Two-phase API — this is the library's raison d'être, designed so
-- parent archetypes can prompt for SCM intent, render content that
-- depends on the answers, then run side effects last:
--
--     local scm = require("scm")
--     scm.prompt(context)                     -- gather answers
--     directory.render("contents/…", context) -- use context.scm to decide
--     scm.finalize(context)                   -- git init + publish
--
-- One-shot API for the common case:
--
--     require("scm").run(context)             -- prompt + finalize
--
-- Modes — `finalize` auto-detects which to use
-- ────────────────────────────────────────────
-- * Scaffold mode (default): `repo_name` names a subdirectory under
--   the destination. `finalize` runs `git init` inside that subdir.
--   This is how scaffolding starters (catalog-starter, library-starter,
--   archetype-starter) work — the parent has rendered files into
--   `<dest>/<repo_name>/` and the library turns it into a repo.
--
-- * In-place mode: the destination directory IS the repo. `finalize`
--   runs `git init` at the destination root. This covers the
--   "standalone inside an existing project" flow — cd into a
--   not-yet-revision-controlled project, run `archetect render scm`,
--   and the library sets up git + optional GitHub remote in place.
--
-- Detection is automatic: in-place when `repo_name` equals the
-- basename of the destination directory; scaffold otherwise. No new
-- flag to thread through callers. Parents can steer the mode by what
-- they pre-set for `repo_name`.
--
-- Control is always via context — anything the user can answer
-- interactively can equally be supplied via `-a key=value` or a
-- YAML answers file.

local M = {}

M.providers = {
	NONE = "None",
	GITHUB_INSTRUCTIONS = "GitHub (Instructions)",
	GITHUB_PUBLISH = "GitHub (Publish)",
}

local function uses_github(provider)
	return provider == M.providers.GITHUB_INSTRUCTIONS or provider == M.providers.GITHUB_PUBLISH
end

-- Return the final path component, or nil for an empty/missing path.
-- Trailing slashes are ignored so `/a/b/` and `/a/b` both give `b`.
--
-- `archetype.destination` is guaranteed absolute by archetect core
-- (`RenderContext::new` absolutizes relative inputs against the process
-- CWD), so we never see a literal `"."` here — the basename is always
-- the real directory name.
local function basename(path)
	if not path or path == "" then
		return nil
	end
	local trimmed = path:gsub("/+$", "")
	if trimmed == "" then
		return nil
	end
	return trimmed:match("([^/]+)$")
end

-- Print the manual-publish recipe. In scaffold mode the user needs
-- to cd into the new subdirectory first; in in-place mode they're
-- already there.
local function print_manual_instructions(scm, in_place)
	output.print("")
	output.print("To publish manually:")
	output.print("")
	if not in_place then
		output.print("cd " .. scm.repo_name)
	end
	output.print("gh repo create " .. scm.slug .. " --" .. scm.visibility .. " --source=. --remote=origin")
	output.print("git push -u origin " .. scm.default_branch)
	output.print("")
end

-- Shared publish-or-instructions flow used after a successful local
-- `git init + commit`. Handles both modes symmetrically — the only
-- difference is the manual-instructions text.
local function publish(repo, scm, in_place)
	if scm.provider == M.providers.GITHUB_PUBLISH then
		local github = require("archetect.github")
		local ok, result = pcall(github.create_repo, scm.slug, { visibility = scm.visibility })
		if not ok then
			log.warn("GitHub publish failed: " .. tostring(result))
			print_manual_instructions(scm, in_place)
		elseif not result.empty then
			-- Remote already has content — refuse to push over it, but
			-- hand the user the commands they can use once they've
			-- resolved the conflict themselves.
			log.warn("Remote " .. scm.slug .. " already has content — skipping push to avoid clobbering.")
			print_manual_instructions(scm, in_place)
		else
			repo:remote_add("origin", scm.ssh_url)
			local push_ok, push_err = pcall(function()
				repo:push("origin", scm.default_branch)
			end)
			if push_ok then
				output.print(
					(result.created and "Created and published to " or "Published to ")
						.. "https://github.com/"
						.. scm.slug
				)
			else
				log.warn("Push failed: " .. tostring(push_err))
				print_manual_instructions(scm, in_place)
			end
		end
	elseif scm.provider == M.providers.GITHUB_INSTRUCTIONS then
		print_manual_instructions(scm, in_place)
	end
end

-- Populate context.scm from a combination of prior answers and any
-- prompts needed to fill gaps. Idempotent — keys already present in
-- the context (answers file, -a flag, parent context:set) are reused.
function M.prompt(context)
	local provider = context:get("scm_provider")
	if not provider then
		context:prompt_select(
			"Source Control:",
			"scm_provider",
			{ M.providers.NONE, M.providers.GITHUB_INSTRUCTIONS, M.providers.GITHUB_PUBLISH },
			{
				default = M.providers.NONE,
				help = "Default is None — SCM is opt-in. Pass "
					.. '`-a scm_provider="GitHub (Instructions)"` (or Publish) '
					.. "for headless runs that want git init + GitHub wiring. "
					.. "Publish requires GITHUB_TOKEN or `gh auth login`.",
			}
		)
		provider = context:get("scm_provider")
	end

	if provider == M.providers.NONE then
		context:set("scm", { provider = provider })
		return context
	end

	-- Repo name — parent archetypes typically pre-set this; only
	-- prompt when running standalone with nothing in context.
	--
	-- The prompt defaults to the basename of the destination
	-- directory, so running standalone inside an existing project
	-- (`cd /path/to/my-project && archetect render scm`) pre-fills
	-- with `my-project` and accepting the default triggers in-place
	-- mode in finalize.
	local repo_name = context:get("repo_name") or context:get("project_name")
	if not repo_name or repo_name == "" then
		context:prompt_text("Repository Name:", "repo_name", {
			placeholder = "my-service",
			default = basename(archetype.destination),
			help = "Name of the git repository. Accepting the default "
				.. "(basename of the destination dir) treats the current "
				.. "directory as the repo itself; typing a different name "
				.. "scaffolds a new subdirectory.",
		})
		repo_name = context:get("repo_name")
	end

	if uses_github(provider) then
		context:prompt_text("GitHub Organization:", "github_owner", {
			placeholder = "your-org or username",
			help = "GitHub organization or user account that will own the repo.",
		})
		context:prompt_select(
			"Repository Visibility:",
			"github_visibility",
			{ "public", "private" },
			{ default = "public" }
		)
		context:prompt_text("Default Branch:", "github_default_branch", {
			default = "main",
		})
	end

	local owner = context:get("github_owner") or ""
	local visibility = context:get("github_visibility") or "public"
	local branch = context:get("github_default_branch") or "main"
	local slug = (uses_github(provider) and owner ~= "" and repo_name ~= "") and (owner .. "/" .. repo_name) or ""
	local ssh_url = slug ~= "" and ("git@github.com:" .. slug .. ".git") or ""
	local https_url = slug ~= "" and ("https://github.com/" .. slug .. ".git") or ""

	context:set("scm", {
		provider = provider,
		owner = owner,
		repo_name = repo_name,
		slug = slug,
		visibility = visibility,
		default_branch = branch,
		ssh_url = ssh_url,
		https_url = https_url,
	})

	return context
end

-- Perform the side-effecting phase. Reads context.scm (which prompt()
-- populated, or that the caller built directly) and:
--   - no-ops when provider == "None"
--   - detects in-place vs scaffold mode from `repo_name` vs the
--     destination basename
--   - warns + skips when a .git or .jj already exists at the target
--   - scaffold-mode only: when the target directory doesn't exist
--     (standalone with no render, or parent never created it),
--     creates the remote or prints instructions without git init
--   - otherwise: git init + add_all + commit, then publish or print
--
-- The GitHub API call is wrapped in pcall so an auth/network failure
-- degrades to printed instructions rather than aborting a run that
-- has already scaffolded + committed the project.
function M.finalize(context)
	local scm = context:get("scm")
	if not scm or not scm.provider or scm.provider == M.providers.NONE then
		return context
	end

	local repo_name = scm.repo_name
	if not repo_name or repo_name == "" then
		log.warn("scm.finalize: no repo_name in context — skipping.")
		return context
	end

	-- In-place when the destination dir *is* the repo dir.
	local in_place = (basename(archetype.destination) == repo_name)

	if in_place then
		-- Check for an existing repo at the destination root, not
		-- under a subdirectory.
		local git_exists = file.exists(".git", { within = Location.Destination })
		local jj_exists = file.exists(".jj", { within = Location.Destination })
		if git_exists or jj_exists then
			local kind = (git_exists and jj_exists) and "git + jj" or (git_exists and "git") or "jj"
			log.warn("Existing " .. kind .. " repo detected at the destination " .. "— skipping init/commit/publish.")
			return context
		end

		local git = require("archetect.git")
		-- git.init(nil, …) initializes the destination directly (no
		-- subdirectory). See archetect-core require_modules.rs.
		local repo = git.init(nil, { branch = scm.default_branch })
		repo:add_all()
		repo:commit("initial commit")

		publish(repo, scm, true)
		return context
	end

	-- Scaffold mode. Location.Destination honors `-d`, so these
	-- checks target the same tree git.init will write to.
	local target_exists = file.exists(repo_name, { within = Location.Destination })
	local git_exists = target_exists and file.exists(repo_name .. "/.git", { within = Location.Destination })
	local jj_exists = target_exists and file.exists(repo_name .. "/.jj", { within = Location.Destination })

	if git_exists or jj_exists then
		local kind = (git_exists and jj_exists) and "git + jj" or (git_exists and "git") or "jj"
		log.warn("Existing " .. kind .. " repo detected at ./" .. repo_name .. " — skipping init/commit/publish.")
		return context
	end

	if not target_exists then
		-- Remote-only: no local tree to init yet. Create the remote
		-- or print instructions, but don't `git init` an empty tree.
		if scm.provider == M.providers.GITHUB_PUBLISH then
			local github = require("archetect.github")
			local ok, result = pcall(github.create_repo, scm.slug, { visibility = scm.visibility })
			if ok then
				if result.created then
					output.print("Created " .. scm.visibility .. " repository at https://github.com/" .. scm.slug)
					output.print("Clone it with: git clone " .. scm.ssh_url)
				else
					output.print("Repository https://github.com/" .. scm.slug .. " already exists.")
				end
			else
				log.warn("GitHub publish failed: " .. tostring(result))
				print_manual_instructions(scm, false)
			end
		else
			print_manual_instructions(scm, false)
		end
		return context
	end

	local git = require("archetect.git")
	local repo = git.init(repo_name, { branch = scm.default_branch })
	repo:add_all()
	repo:commit("initial commit")

	publish(repo, scm, false)
	return context
end

-- Convenience: prompt + finalize. Used by the standalone archetype
-- shim and by parents that don't need to render content between the
-- two phases.
function M.run(context)
	M.prompt(context)
	M.finalize(context)
	return context
end

return M
