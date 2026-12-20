> **Historical design record** — this document may not describe
> current behavior. See [README.md](../README.md) and
> [docs/guides/](guides/) for current guidance.

# Provider-native repository URLs and API resolution

- **Retrieved:** 2026-12-20 UTC.
- **Question:** How should pasted GitHub, GitLab, and Bitbucket repository/root/tree/blob URLs be parsed, and which provider APIs resolve refs, list trees, and fetch files?
- **Method:** Read current first-party product documentation and REST API references only. No runtime probes were performed. Behavior is marked **documented** only when the cited page states it; otherwise it is explicitly called undocumented or uncertain.

## Main result

The APIs are easier to make unambiguous than the browser URLs. GitHub and GitLab separate `ref` and `path` into distinct API parameters. Bitbucket combines both in one `/src/{commit}/{path}` suffix and its source-URL documentation says forward slashes are not supported in branch names. No provider documentation found here specifies a public “longest matching ref wins” rule for splitting an unencoded browser path into `<ref>/<path>`.

Parsing rules that are safe to implement from the documentation:

1. Treat browser ref/path splitting as an **input-resolution problem**, not a deterministic grammar problem. Enumerate branches and tags, prefer exact commit-SHA recognition, and disambiguate through API lookups rather than copying any undocumented longest-match heuristic.
2. Preserve the original pasted case and encoding for repository paths; only GitHub explicitly documents owner/repository API path parameters as case-insensitive.
3. Strip fragments and UI query parameters before semantic parsing. Do not treat Git clone URLs with `.git` or embedded credentials as proof that those forms are canonical browser URLs.
4. After resolving a mutable branch or tag, record the returned commit SHA with the imported content. Branch and tag names are movable Git references; GitHub explicitly warns that a Git reference can be rewritten. [GH-refs]

## GitHub (`github.com`)

### URL shapes

| Input kind | Shape | Evidence status |
| --- | --- | --- |
| Repository root | `https://github.com/<owner>/<repo>` | Documented as the web/clone repository form; clone examples are shown both with and without a trailing `.git`. [GH-clone][GH-remotes] |
| Directory/tree view | `https://github.com/<owner>/<repo>/tree/<ref>[/<path>]` | GitHub API examples produce `https://github.com/octocat/Hello-World/tree/main` as the branch HTML URL, and GitHub documentation links to nested examples such as `https://github.com/github/docs/tree/main/content`. This establishes the shape by official example, but the inspected documentation does not provide a complete formal grammar for it. [GH-branches][GH-tree-example] |
| File/blob view | `https://github.com/<owner>/<repo>/blob/<ref>/<path>` | Documented with both branch and full commit-SHA examples. [GH-permalinks] |
| Commit permalink | Same `/blob/<full-commit-sha>/<path>` shape | Documented: pressing `y` substitutes a commit ID for the branch name; any identifier resolvable to a commit, including a branch, SHA, or tag, can appear in the URL. [GH-permalinks] |
| Raw file web URL | `https://raw.githubusercontent.com/<owner>/<repo>/<ref>/<path>` | Documented example: `https://raw.githubusercontent.com/octocat/Spoon-Knife/main/index.html`; the docs say raw formats are served through this host. [GH-limits] |

### Slashy branch ambiguity

GitHub documents that branch and tag names may contain `/`, with examples such as `area/item` and `level-1/level-2/level-3`. [GH-special-refs] It also documents that `/blob/<ref>/<path>` accepts identifiers including branches, tags, and SHAs. [GH-permalinks] The documentation inspected does **not** state how the browser chooses the boundary when both the ref and path contain slashes, and does **not** document longest-match behavior.

The main content API avoids this ambiguity: `GET /repos/{owner}/{repo}/contents/{path}` takes `path` in the URL and the commit/branch/tag in the separate `ref` query parameter. [GH-contents] Branch/ref lookup endpoints likewise do not append a repository file path after the branch parameter. Therefore the slashy browser ambiguity need not be reproduced in API calls.

There is a second ambiguity between a branch and tag with the same short name. GitHub's low-level ref endpoints require the namespace prefix (`heads/<branch>` or `tags/<tag>`), while `GET /repos/{owner}/{repo}/commits/{ref}` documents refs as a SHA, `heads/BRANCH_NAME`, or `tags/TAG_NAME`. [GH-refs][GH-commits] The docs do not state a general short-name precedence rule.

### API endpoints

Base URL: `https://api.github.com`.

| Purpose | Endpoint and important behavior |
| --- | --- |
| List branches | `GET /repos/{owner}/{repo}/branches`; each item has `name` and `commit.sha`. [GH-branches] |
| List tags | `GET /repos/{owner}/{repo}/tags`. [GH-repos] |
| List refs | `GET /repos/{owner}/{repo}/git/matching-refs/{ref}`; use `heads/<branch>` or `tags/<tag>`. Omitting the final ref returns all refs, including non-branch/tag namespaces if present. [GH-refs] |
| Get exact ref | `GET /repos/{owner}/{repo}/git/ref/{ref}` with `heads/<branch>` or `tags/<tag>`; 404 if no exact match. Note that annotated-tag refs may identify a tag object rather than directly identifying a commit; inspect `object.type`. [GH-refs] |
| Directory listing at ref+path | `GET /repos/{owner}/{repo}/contents/{path}?ref=<ref>`; directory responses are arrays (or `entries` with the object media type). Omitting `path` lists the root; omitting `ref` uses the default branch. Directory listing is capped at 1,000 files; use Git Trees for larger cases. [GH-contents] |
| Raw file at ref+path | Same endpoint with `Accept: application/vnd.github.raw+json`; the default JSON representation base64-encodes file content. Files over 100 MB are unsupported by this endpoint. [GH-contents] |
| Recursive tree | `GET /repos/{owner}/{repo}/git/trees/{tree_sha}` supports recursion when `recursive` is present (the docs say any value, including `0`, enables it). Despite the parameter name, it accepts a tree SHA or branch/tag ref; it does not accept a repository subdirectory path. [GH-trees] |
| Resolve ref to commit | `GET /repos/{owner}/{repo}/commits/{ref}` returns the commit object and its top-level `sha`; documented ref forms are SHA, `heads/BRANCH_NAME`, or `tags/TAG_NAME`. For branches, `GET /repos/{owner}/{repo}/branches/{branch}` directly returns `commit.sha`. [GH-commits][GH-branches] |

### Default branch

`GET /repos/{owner}/{repo}` returns repository metadata including `default_branch`. [GH-repos]

### Authentication and public access

GitHub documents Bearer authentication as `Authorization: Bearer <token>`; in most cases `Bearer` or `token` schemes work, but Bearer is the safe documented form. Supported token families include fine-grained and classic personal access tokens, GitHub App tokens, OAuth app tokens, and `GITHUB_TOKEN` in Actions. Endpoint pages state the permission needed and whether unauthenticated use is allowed for public resources. [GH-auth] For example, repository metadata, branches, and contents can be used without authentication when only public resources are requested. [GH-repos][GH-branches][GH-contents]

### Rate limits

- Unauthenticated REST requests are limited to **60 requests/hour per originating IP address**. [GH-rate]
- User-authenticated REST requests generally share **5,000 requests/hour per user**; some GitHub Enterprise Cloud app cases have 15,000/hour. [GH-rate]
- GitHub App installation tokens start at 5,000/hour and can scale by repositories/users; `GITHUB_TOKEN` is 1,000/hour per repository, or 15,000 in the documented Enterprise Cloud case. [GH-rate]
- Separate secondary limits also apply, including concurrency and per-minute compute/point limits. [GH-rate]

### Canonicalization edge cases

- API path parameters `owner` and `repo` are explicitly **not case-sensitive**; `repo` is explicitly the name **without** `.git`. [GH-repos]
- HTTPS clone remotes are documented as `https://github.com/user/repo.git`, while cloning examples also use the same URL without `.git`. If an input is known to be a clone URL, `.git` is a documented Git remote suffix that can be normalized away for provider-native parsing; the inspected docs do not state browser redirect behavior for `/owner/repo.git` or a collision rule for repository names that themselves end in `.git`. [GH-remotes][GH-clone]
- No first-party documentation located here states canonical behavior for trailing slashes, a `www.github.com` host alias, or embedded HTTPS userinfo such as `https://user@github.com/owner/repo`. Do not infer a contract. SSH remote syntax `git@github.com:owner/repo.git` is documented, but it is not an HTTPS browser URL. [GH-remotes]

## GitLab (`gitlab.com`)

### URL shapes

GitLab project paths can include nested groups/subgroups. GitLab routing documentation says project/group paths are wildcarded and introduces the `/-/` scope specifically to separate those variable-length paths from project routes. Therefore everything before the first literal `/-/` path segment in a repository action URL is the full project path; do not assume exactly two owner/repo segments. [GL-routing]

| Input kind | Shape | Evidence status |
| --- | --- | --- |
| Repository/project root | `https://gitlab.com/<namespace>/<project>` or nested `https://gitlab.com/<group>/<subgroup>/<project>` | Nested wildcard paths and project examples are documented. [GL-routing][GL-projects-ui] |
| Project ID aliases | `/projects/<id>` and `/-/p/<id>` | Documented project-root aliases. [GL-projects-ui] |
| Directory/tree view | `https://gitlab.com/<full-project-path>/-/tree/<ref>[/<path>]` | Documented examples include `/<project>/-/tree/<branch>` and branch API `web_url` values of the form `/my-group/my-project/-/tree/main`. [GL-tree-browser][GL-branches] |
| File/blob view | `https://gitlab.com/<full-project-path>/-/blob/<ref>/<path>` | Explicitly documented in GitLab's repository MCP URL example. [GL-mcp-file] |
| Raw file web URL | `https://gitlab.com/<full-project-path>/-/raw/<ref>/<path>` | Documented as the raw-link form for repository images. [GL-badges] |
| Unscoped raw variant | `https://gitlab.com/<full-project-path>/raw/<ref>/<path>` | GitLab's raw-rate-limit documentation uses an unscoped `/raw/master/...` example. The docs do not say whether this is a permanent synonym or merely a compatibility route; do not treat equivalence with `/-/raw/` as established without runtime qualification. [GL-raw-rate] |
| Commit permalink | `/-/blob/<full-40-char-commit-sha>/<path>` | Documented example. GitLab embeds permalinks only when they contain the full 40-character SHA, but that embedding requirement is not itself proof that branch/tag links are invalid browser links. [GL-markdown-embed] |
| Directory permalinks | Copied from files or directories with **Copy permalink**/`y` | Documented as a feature for files, directories, and sections, but the page does not spell out the emitted directory URL grammar. [GL-files] |

### Slashy branch and ref ambiguity

GitLab documents that branch names are case-sensitive and warns against consecutive slashes, but slash-containing branch names are otherwise a normal Git pattern; its API encoding documentation explicitly handles branches and tags containing `/`. [GL-branches-user][GL-rest]

For API calls, the resolution is unambiguous when the caller supplies whole parameters: file path, branch, tag, and project path path-parameters must be URL-encoded, so `/` inside one parameter becomes `%2F`. Repository tree and file endpoints also accept `ref` separately from `path` or `file_path`. [GL-rest][GL-repositories][GL-files-api]

For browser URLs, the inspected docs do **not** publish the algorithm that splits unencoded `/-/tree/<ref>/<path>` text at the correct boundary. GitLab frontend development docs say tree/blob routes are registered in decoded, encoded, encoded-slash, and plain variants so refs with special characters resolve regardless of backend encoding. That is evidence of complexity, not a public resolution rule. [GL-repository-apps] No longest-match rule is documented.

GitLab additionally has branch-versus-tag ambiguity. Frontend documentation describes an `ambiguous_ref` modal and says a valid `ref_type` query parameter suppresses it; repository-history examples use `?ref_type=heads`. [GL-repository-apps][GL-history] This parameter disambiguates the ref kind. The inspected documentation does not establish that it solves the `<ref>` versus `<path>` slash-boundary split. GitLab CI documentation independently says short branch/tag spellings can be ambiguous and recommends fully qualified refs such as `refs/heads/<branch>` or `refs/tags/<tag>` for CI includes. [GL-ci-yaml] Pipeline-schedule documentation likewise describes short-ref expansion failing when a branch and tag share the same name. [GL-pipeline-refs] Do not assume every repository API accepts full `refs/heads/...` spelling unless its endpoint documentation says so.

### API endpoints

Base URL: `https://gitlab.com/api/v4`.

| Purpose | Endpoint and important behavior |
| --- | --- |
| List branches | `GET /projects/:id/repository/branches`; `:id` is numeric ID or URL-encoded full project path. Responses include `commit` details and a `default` boolean. Publicly accessible repositories may be read unauthenticated. [GL-branches] |
| Get branch | `GET /projects/:id/repository/branches/:branch`; branch must be URL-encoded (`feature/foo` as `feature%2Ffoo`). [GL-branches][GL-rest] |
| List tags | `GET /projects/:id/repository/tags`; publicly accessible repositories do not require authentication. [GL-tags] |
| List refs generally | No general public REST “list all refs” endpoint was found in the GitLab API documentation inspected. Use branches and tags endpoints. |
| Directory listing at ref+path | `GET /projects/:id/repository/tree?path=<path>&ref=<ref>`; `recursive=true` is supported. `ref` is documented as a branch or tag name and defaults to the default branch; unlike the file endpoints, this row's documentation does not list commit SHA as an accepted `ref`. Since 17.7, a missing path returns 404 rather than 200 with an empty array. [GL-repositories] |
| File metadata/base64 at ref+path | `GET /projects/:id/repository/files/:file_path?ref=<ref>`; `file_path` is one URL-encoded parameter, and `ref` is **required** but may be branch, tag, or commit. `HEAD` means the default branch. Content is Base64 and some non-UTF-8 text can be transcoded. [GL-files-api] |
| Exact raw bytes at ref+path | `GET /projects/:id/repository/files/:file_path/raw?ref=<ref>`; same encoded file path; default ref is project `HEAD`. `lfs=true` returns LFS content instead of the pointer when applicable. [GL-files-api] |
| Resolve ref to commit | `GET /projects/:id/repository/commits/:sha`; despite the parameter name, docs say it may be a commit hash or the name of a branch or tag. Response `id` is the commit SHA. [GL-commits] |

### Default branch

`GET /projects/:id` returns project metadata including `default_branch`; it can be accessed unauthenticated when the project is publicly accessible. [GL-projects-api]

### Authentication and public access

GitLab says most API requests require authentication or return only public data without it. Authentication methods include OAuth 2.0 tokens, personal/project/group access tokens, session cookies, and job tokens for selected endpoints. Personal/project/group tokens can be sent as `PRIVATE-TOKEN: <token>` (recommended) or as `Authorization: Bearer <token>`; OAuth tokens use Bearer. Publicly accessible repository/project endpoints explicitly say they can be accessed unauthenticated. [GL-auth][GL-projects-api][GL-repositories][GL-files-api]

### Rate limits

GitLab.com currently documents a tier-aware system in which authenticated Free traffic has a sustained **5,000 requests/hour per user** allowance and unauthenticated traffic has **60 requests/hour per IP address**. Premium and Ultimate sustained values are documented but were not yet in effect at retrieval time according to the page. These plan limits coexist with current limits, and the lower applicable limit wins. [GL-rate]

Relevant current limits include authenticated API traffic at **2,000 requests/minute per user**, all traffic at **2,000 requests/minute per IP**, raw endpoint traffic at **300 requests/minute per project/commit/file path**, unauthenticated raw endpoint traffic at **800 requests/minute per project**, and repository-files API requests at **500 requests/minute per IP address and file path**. Some endpoint-specific limits also exist. [GL-rate]

### Canonicalization edge cases

- Project lookup by API requires the complete namespaced path to be URL-encoded as one `id` parameter. [GL-rest]
- GitLab documents branch names as case-sensitive. The inspected documentation does not provide a general statement that project URL lookup is case-insensitive, so preserve the pasted project-path case. [GL-branches-user]
- Clone URLs are documented with a `.git` suffix. Embedded credentials in HTTPS clone URLs are documented but explicitly warned against because they persist tokens in shell history and `.git/config`. These are Git remote forms, not evidence that embedded credentials belong in canonical browser URLs. [GL-pat]
- No first-party documentation located here states canonical behavior for trailing slashes or a `www.gitlab.com` host alias. Redirects after project/group renames are documented and should be followed for GET/HEAD API calls. [GL-rest][GL-repo-renames]

## Bitbucket Cloud (`bitbucket.org`)

### URL shapes

| Input kind | Shape | Evidence status |
| --- | --- | --- |
| Repository root | `https://bitbucket.org/<workspace-id>/<repo-slug>` | Documented. Workspace ID, not necessarily the owner's username, forms repository URLs. [BB-create][BB-workspace-urls] |
| Directory or file source view | `https://bitbucket.org/<workspace>/<repo>/src/<commitish>/<path>` | Documented source-view URI template. Bitbucket does not document separate tree/blob path verbs; the same `/src/` route covers source browsing. [BB-source-url] |
| Root of a branch/tree | `/src/<commitish>/` | Repository-import examples use `/src/main/`; the API root-source endpoint separately redirects to the main branch root. [BB-pipe-import][BB-source-api] |
| Commit permalink | Same `/src/<commit-sha>/<path>` shape | `commitish` is documented as a branch/tag ref or commit SHA. No separate permalink command or distinct shape is documented in the inspected page. [BB-source-url] |
| Raw view/download | UI exposes **Open Raw**; no separate web raw-path grammar is documented in the inspected page | The documented programmatic raw form is the API `/src/{commit}/{path}` endpoint itself. [BB-download][BB-source-api] |

### Slashy branch ambiguity

This is the sharpest provider difference. Atlassian's source-view documentation defines `commitish` as a branch/tag ref or commit SHA but says: **“Forward slashes are not supported in branch names.”** [BB-source-url] Read in context, this is a limitation of the source-view `commitish` URL slot, not a platform-wide prohibition on slashy branches: Bitbucket branch documentation lists `/` as safe punctuation, and branching-model documentation uses prefixes such as `feature/`. [BB-branch][BB-branching-model]

No documented browser or API rule was found for deciding which trailing segments belong to a slashy ref versus the file path. No longest-match rule is documented. The REST source endpoint has the same combined shape `/src/{commit}/{path}`. [BB-source-api] The robust documented workflow is therefore:

1. List or query refs with `GET /repositories/{workspace}/{repo_slug}/refs`, `/refs/branches`, or `/refs/tags`.
2. Match the branch/tag name as data, not as an ambiguous prefix of the file path.
3. Read the ref object's `target.hash` commit SHA.
4. Fetch content with `/src/<commit-sha>/<path>`, where the first component is unambiguously a SHA. [BB-refs][BB-source-api]

The refs API example output itself contains links for a slashy branch name (`issue-9.3/AUI-5343-assistive-class`) as unencoded extra path segments under `/refs/branches/`; however, the documentation does not explicitly state the encoding or wildcard-capture contract for `GET .../refs/branches/{name}`. Prefer listing/filtering when certainty matters. [BB-refs]

### API endpoints

Base URL: `https://api.bitbucket.org/2.0`.

| Purpose | Endpoint and important behavior |
| --- | --- |
| List branches and tags together | `GET /repositories/{workspace}/{repo_slug}/refs`; paginated refs include `name` and `target`. [BB-refs] |
| List branches | `GET /repositories/{workspace}/{repo_slug}/refs/branches`. [BB-refs] |
| Get branch | `GET /repositories/{workspace}/{repo_slug}/refs/branches/{name}`; response branch object includes `target.hash`. Docs say not to include `refs/heads` in the name. [BB-refs] |
| List tags | `GET /repositories/{workspace}/{repo_slug}/refs/tags`. [BB-refs] |
| Get tag | `GET /repositories/{workspace}/{repo_slug}/refs/tags/{name}`. [BB-refs] |
| Main-branch root listing | `GET /repositories/{workspace}/{repo_slug}/src`; redirects to the root directory listing on the main branch. [BB-source-api] |
| Directory listing at ref+path | `GET /repositories/{workspace}/{repo_slug}/src/{commit}/{path}`; if path is a directory, returns a paginated list of file/directory objects. `format=meta` returns metadata rather than ordinary listing/content semantics. The API text says “specified revision,” and Atlassian's download example uses a branch name in this slot. [BB-source-api][BB-download] |
| Raw file at ref+path | Same endpoint. If path is a file, the response body is the exact raw content; content type is filename-extension-derived, no recoding occurs, and `Content-Disposition` is `attachment`. LFS files return a 301 to media services. [BB-source-api][BB-download] |
| Resolve branch/tag to commit | Use the appropriate ref object and read `target.hash`. There is no documented general `/refs/{name}` endpoint in the inspected reference. [BB-refs] |
| Get commit | `GET /repositories/{workspace}/{repo_slug}/commit/{commit}` returns a commit object containing `hash`. The parameter documentation does not clearly state that a branch/tag name is accepted, so do not use it as the primary short-ref resolver. [BB-commits] |

### Default branch

`GET /repositories/{workspace}/{repo_slug}` returns the repository object, whose schema includes `mainbranch`. [BB-repositories] The source API root endpoint `/src` is also documented as redirecting to the root directory on the main branch. [BB-source-api]

### Authentication and public access

The repositories API is described as allowing access to public repositories, and the rate-limit documentation explicitly accounts for anonymous API calls. Together these document anonymous API access in general; however, Bitbucket's endpoint references usually list required scopes and are less explicit than GitHub/GitLab about which public repository endpoints work unauthenticated. Treat endpoint-level anonymous behavior as less precisely documented and validate it before depending on it. Private repository access requires authorized credentials. [BB-repositories][BB-rate][BB-refs]

Documented credential forms include:

- repository, project, or workspace access tokens sent as `Authorization: Bearer <access_token>`;
- personal API tokens using HTTP Basic authentication with the Atlassian account email as username and token as password, or alternatively Bearer authentication with the token alone;
- OAuth 2.0 Bearer tokens in `Authorization: Bearer <access_token>`. [BB-auth][BB-repo-token][BB-api-tokens]

App passwords are deprecated in favor of API tokens. [BB-auth] For Git over HTTPS, Bitbucket documents usernames embedded before the host, including token-specific static usernames, but warns against storing tokens in URLs. Those are Git remote forms, not canonical browser URL forms. [BB-api-tokens]

### Rate limits

Bitbucket documents:

- anonymous requests: **60 requests/hour per IP address** across API resources;
- authenticated repository-data requests (`/2.0/repositories/*`): **1,000–10,000 requests/hour**, with scaled limits;
- authenticated raw-file access: **5,000 requests/hour**;
- authenticated Git operations: **60,000 requests/hour**. [BB-rate]

The page warns that resource/rate limits and paging sizes are not part of the stable API and can change dynamically. Unauthenticated calls are measured by IP; authenticated calls by user ID, token, or OAuth consumer depending on credential type. [BB-rate]

### Canonicalization edge cases

- Repository slugs are URL-friendly generated forms. Uppercase display names are converted to lowercase in repository URLs, and duplicate resulting URLs are prevented. Workspace IDs can only contain lowercase letters without spaces or special characters. Thus lowercase URL identity is documented for the canonical Bitbucket forms. [BB-slug][BB-create-repo-case][BB-workspace-id]
- Workspace ID and username are separate. Do not construct URLs as `<owner.username>/<repo.slug>`; use the workspace slug or, preferably, hypermedia links returned by the API. [BB-workspace-urls]
- HTTPS Git remote syntax is documented as `https://<username>@bitbucket.org/<workspace_ID>/<repo_name>.git`; this documents embedded userinfo and `.git` for Git remotes, not for browser source URLs. [BB-remote-url]
- No first-party documentation located here states canonical behavior for trailing slashes or a `www.bitbucket.org` alias, although one workspace page writes `www.bitbucket.org/<workspace ID>/<repo name>` in explanatory text. Treat `bitbucket.org` as the documented canonical host and do not rely on alias behavior without runtime qualification. [BB-workspace]

## Cross-provider URL comparison

| Capability | GitHub | GitLab | Bitbucket Cloud |
| --- | --- | --- | --- |
| Root grammar | `/owner/repo` exactly two repository identity segments | `/<variable-length project path>`; `/-/` separates project path from actions | `/workspace/repo` exactly two identity segments |
| Directory marker | `/tree/` | `/-/tree/` | `/src/` |
| File marker | `/blob/` | `/-/blob/` | `/src/` (same as directory) |
| Raw web form | `raw.githubusercontent.com/owner/repo/ref/path` | `/-/raw/ref/path`; unscoped `/raw/ref/path` also appears in docs | No distinct documented raw web grammar; use API `/src` |
| SHA permalink | `/blob/<sha>/<path>` documented | `/-/blob/<sha>/<path>` documented | `/src/<sha>/<path>` documented |
| Slashy-ref contract | Slashy refs valid; browser split algorithm undocumented | Slashy refs valid; browser split algorithm undocumented; encoded/special-ref routes exist internally | Source URL docs say slashy branch names unsupported in `commitish`; use SHA |
| Namespace ambiguity | Use `heads/` or `tags/` forms in low-level APIs; short-name precedence undocumented | `ref_type` can distinguish web UI heads/tags; API short-ref precedence not generally documented | Resolve branches and tags as data through separate refs endpoints |

## Cross-provider API comparison

| Purpose | GitHub REST | GitLab REST v4 | Bitbucket REST 2.0 |
| --- | --- | --- | --- |
| List branches | `GET /repos/{owner}/{repo}/branches` | `GET /projects/:id/repository/branches` | `GET /repositories/{workspace}/{repo_slug}/refs/branches` |
| List tags | `GET /repos/{owner}/{repo}/tags` | `GET /projects/:id/repository/tags` | `GET /repositories/{workspace}/{repo_slug}/refs/tags` |
| List refs together | `GET /repos/{owner}/{repo}/git/matching-refs/{ref}` or omit ref for all | No general endpoint found | `GET /repositories/{workspace}/{repo_slug}/refs` |
| Tree at ref+path | `GET /repos/{owner}/{repo}/contents/{path}?ref=R` | `GET /projects/:id/repository/tree?path=P&ref=R` | `GET /repositories/{workspace}/{repo_slug}/src/{commit}/{path}` |
| Raw file | Same contents endpoint + `Accept: application/vnd.github.raw+json` | `GET /projects/:id/repository/files/:file_path/raw?ref=R` | Same `/src/{commit}/{path}` endpoint when path is a file |
| Resolve ref | `GET /repos/{owner}/{repo}/commits/{ref}` | `GET /projects/:id/repository/commits/:sha` | Read `target.hash` from branch/tag ref object |
| Default branch | `GET /repos/{owner}/{repo}` → `default_branch` | `GET /projects/:id` → `default_branch` | `GET /repositories/{workspace}/{repo_slug}` → `mainbranch` |
| Public unauthenticated access | Yes for public-resource endpoints | Yes where endpoint/project is publicly accessible | Public/anonymous access documented generally; exact endpoint coverage less explicit |
| Unauthenticated rate | 60/hour/IP | 60/hour/IP plus other current ceilings | 60/hour/IP |

## Implementation consequences bounded by the evidence

- Parse GitLab scoped tree/blob/raw URLs by locating the first `/-/` segment; handle the documented unscoped `/raw/` compatibility-looking form separately rather than forcing it into that rule. For GitHub and Bitbucket, owner/workspace and repo/slug are exactly the first two path segments in the documented forms.
- Treat a 40-hex ref-shaped segment as a strong commit-SHA candidate, but still resolve it through the provider. GitLab prohibits branch names consisting of 40 hexadecimal characters because they resemble commit hashes; GitHub does not make an equivalent statement in the inspected docs. [GL-branches-user]
- If a pasted ref is a branch or tag, resolve and persist the commit SHA before inventory/import. This avoids mutable-ref drift and, for Bitbucket, bypasses the slashy-ref `/src` limitation.
- Do not silently implement “longest matching ref” as provider semantics. It may be a useful client-side candidate-generation strategy after listing refs, but this research found no provider documentation establishing it as the web UI's contract.
- Preserve credential-bearing URLs only long enough to reject or normalize them deliberately. Embedded credentials can expose tokens in logs and configuration; GitLab and Bitbucket explicitly warn against token-in-URL storage. [GL-pat][BB-api-tokens]

## Primary sources

### GitHub

[GH-auth]: https://docs.github.com/en/rest/authentication/authenticating-to-the-rest-api
[GH-branches]: https://docs.github.com/en/rest/branches/branches
[GH-clone]: https://docs.github.com/en/repositories/creating-and-managing-repositories/cloning-a-repository
[GH-commits]: https://docs.github.com/en/rest/commits/commits#get-a-commit
[GH-contents]: https://docs.github.com/en/rest/repos/contents
[GH-limits]: https://docs.github.com/en/repositories/creating-and-managing-repositories/repository-limits
[GH-permalinks]: https://docs.github.com/en/repositories/working-with-files/using-files/getting-permanent-links-to-files
[GH-rate]: https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api
[GH-refs]: https://docs.github.com/en/rest/git/refs
[GH-remotes]: https://docs.github.com/en/get-started/git-basics/about-remote-repositories
[GH-repos]: https://docs.github.com/en/rest/repos/repos
[GH-special-refs]: https://docs.github.com/en/get-started/using-git/dealing-with-special-characters-in-branch-and-tag-names
[GH-tree-example]: https://docs.github.com/en/contributing/writing-for-github-docs/templates
[GH-trees]: https://docs.github.com/en/rest/git/trees

### GitLab

[GL-auth]: https://docs.gitlab.com/api/rest/authentication/
[GL-badges]: https://docs.gitlab.com/user/project/badges/
[GL-branches]: https://docs.gitlab.com/api/branches/
[GL-branches-user]: https://docs.gitlab.com/user/project/repository/branches/
[GL-ci-yaml]: https://docs.gitlab.com/ci/yaml/
[GL-commits]: https://docs.gitlab.com/api/commits/
[GL-files]: https://docs.gitlab.com/user/project/repository/files/
[GL-files-api]: https://docs.gitlab.com/api/repository_files/
[GL-history]: https://docs.gitlab.com/user/project/repository/files/git_history/
[GL-markdown-embed]: https://docs.gitlab.com/user/markdown/#embed-code-from-a-repository
[GL-mcp-file]: https://docs.gitlab.com/user/model_context_protocol/mcp_server_tools_repository/
[GL-pat]: https://docs.gitlab.com/user/profile/personal_access_tokens/
[GL-pipeline-refs]: https://docs.gitlab.com/api/pipeline_schedules/
[GL-projects-api]: https://docs.gitlab.com/api/projects/
[GL-projects-ui]: https://docs.gitlab.com/user/project/working_with_projects/
[GL-rate]: https://docs.gitlab.com/user/gitlab_com/rate_limits/
[GL-raw-rate]: https://docs.gitlab.com/administration/settings/rate_limits_on_raw_endpoints/
[GL-repositories]: https://docs.gitlab.com/api/repositories/
[GL-repository-apps]: https://docs.gitlab.com/development/fe_guide/source_code/repository_blob_apps/
[GL-repo-renames]: https://docs.gitlab.com/user/project/repository/
[GL-rest]: https://docs.gitlab.com/api/rest/
[GL-routing]: https://docs.gitlab.com/development/routing/
[GL-tags]: https://docs.gitlab.com/api/tags/
[GL-tree-browser]: https://docs.gitlab.com/user/project/repository/files/file_tree_browser/

### Bitbucket Cloud

[BB-api-tokens]: https://support.atlassian.com/bitbucket-cloud/docs/using-api-tokens/
[BB-auth]: https://developer.atlassian.com/cloud/bitbucket/rest/intro/#authentication
[BB-branch]: https://support.atlassian.com/bitbucket-cloud/docs/branch-a-repository/
[BB-branching-model]: https://support.atlassian.com/bitbucket-cloud/docs/configure-a-projects-branching-model/
[BB-commits]: https://developer.atlassian.com/cloud/bitbucket/rest/api-group-commits/
[BB-create]: https://support.atlassian.com/bitbucket-cloud/docs/create-a-git-repository/
[BB-create-repo-case]: https://support.atlassian.com/bitbucket-cloud/docs/create-a-repository/
[BB-download]: https://support.atlassian.com/bitbucket-cloud/kb/how-to-download-specific-files-from-a-bitbucket-repository/
[BB-pipe-import]: https://support.atlassian.com/bitbucket-cloud/docs/write-a-pipe-for-bitbucket-pipelines/
[BB-rate]: https://support.atlassian.com/bitbucket-cloud/docs/api-request-limits/
[BB-refs]: https://developer.atlassian.com/cloud/bitbucket/rest/api-group-refs/
[BB-repo-token]: https://support.atlassian.com/bitbucket-cloud/docs/using-access-tokens/
[BB-remote-url]: https://support.atlassian.com/bitbucket-cloud/docs/change-the-remote-url-to-your-repository/
[BB-repositories]: https://developer.atlassian.com/cloud/bitbucket/rest/api-group-repositories/
[BB-slug]: https://support.atlassian.com/bitbucket-cloud/kb/what-is-a-repository-slug/
[BB-source-api]: https://developer.atlassian.com/cloud/bitbucket/rest/api-group-source/
[BB-source-url]: https://support.atlassian.com/bitbucket-cloud/docs/hyperlink-to-source-code-in-bitbucket/
[BB-workspace]: https://support.atlassian.com/bitbucket-cloud/docs/what-is-a-workspace/
[BB-workspace-id]: https://support.atlassian.com/bitbucket-cloud/docs/change-a-workspace-id/
[BB-workspace-urls]: https://developer.atlassian.com/cloud/bitbucket/bitbucket-api-changes-workspaces/
