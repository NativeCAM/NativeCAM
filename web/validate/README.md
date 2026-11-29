# validate.nativecam.org

The [Validation Handbook](../../docs/validation/README.md) as an interactive site. A user describes their machine, sees only the tests that apply, works through each test one level at a time (0 read the file, 1 air cut, 2 shallow cut, 3 full cut), and reports "This worked!" or "This didn't work :(" with measurements and photos. Progress is remembered across visits.

It never sends anything to a machine. It guides a person; the person decides whether a file is fit to run, and runs it.

## How it's built

| Part | What it is |
|---|---|
| `tools/build-content.py` | Turns `docs/validation/handbook/` and `docs/validation/images/` into `public/content.json` and `public/images/`, with the same parser and Markdown renderer as the PDF (`docs/validation/tools/kitlib.py`, `mdlib.py`). Neither output is committed: they're rebuilt on every build, and `docs/validation/build-kit.sh` rebuilds them too, so a kit rebuild updates the site. |
| `data/controllers.json` | What each controller can do with a rotary axis (from `docs/agents/machines-and-posts.md`). The build fails if a controller has no test page or a test names an unknown controller. |
| `public/` | The static front end: `index.html`, `app.css`, and `src/` (`logic.js` filtering and progress rules, `report.js` the report form's rules, `app.js` the views). No framework and no bundler. |
| `functions/` | Cloudflare Pages Functions: the API under `/api/` (`functions/_lib/api.js`). |
| `migrations/` | The D1 (SQLite) schema. |
| `test/` | `node --test`: filtering and progress (`logic.test.mjs`), the API and report rules against an in-memory SQLite (`api.test.mjs`), and the content split (`content.test.mjs`). |

**Which tests apply.** A test page's front matter can say `controller: <id>` (the controller tests) and `requires: <features>`; a family page can say `requires:` for all its tests. The features are `rotary`, `rotary-driven` (the controller turns A), `rotary-hand` (the job stops for a hand turn), `g93` (wrapped and 3D rotary jobs) and `form-bits`. `public/src/logic.js` works out which features a profile has. The controller and basics families are always included; the user picks the rest.

**How a page is split into levels.** "What to check at Level 0" goes with Level 0, "Setup" with the first level that moves the machine. Each "Steps" item goes with the levels it names ("Level 3", "Levels 0, 1 and 3", "air cut"); an item that names none goes with the one before. "Pass criteria" shows at the test's last level and becomes the report form's measurement rows. The handbook's generic procedure for each level (`front/05-levels.md`) is shown with every level. The safety page (`front/02-safety.md`) must be ticked through once before the first level that moves the machine.

**Progress.** Kept in the browser's local storage and, when the server is reachable, against an anonymous resume code (a random token; only its SHA-256 is stored). The resume code moves progress to another device. Each level must be marked before the next is shown; Level 2 can be skipped; a failed level stays current.

**Reports.** Validated in the browser and again on the server with the same rules (`public/src/report.js`). Up to 6 photos of 8 MB, JPEG or PNG: the browser re-encodes them (dropping EXIF), and the server checks their bytes and strips JPEG APP1–15/COM segments and PNG text/eXIf chunks. Contact details are optional and stored apart from the report's body. Nothing becomes a GitHub issue automatically: `GET /api/admin/reports` gives maintainers each report with an issue draft in the handbook's "Reporting a result" form.

**Spam.** No IP addresses are stored. Instead: a hidden form field bots fill in (the report looks accepted and nothing is stored), a new resume code must be 10 s old before it can report, at most 40 reports a day per code, and site-wide caps of 300 reports and 200 new codes an hour (all in `wrangler.toml`). If that isn't enough once it's live, Cloudflare Turnstile on `POST /api/sessions` is the next step; it needs a site key from the account owner.

**Wording.** The handbook (`back/03-reporting.md`) still tells people to open GitHub issues, and the site shows that page under Handbook. The site's own forms say reports are stored for the maintainers. Changing the handbook's wording to point at the site waits on the maintainer and the user agreeing to it.

## Running it locally

Needs Python 3, Node 22+ and wrangler 4 (`npm i -g wrangler`). No Cloudflare account: wrangler runs D1 and R2 locally under `.wrangler/`.

```bash
cd web/validate
echo "ADMIN_TOKEN=$(openssl rand -hex 24)" > .dev.vars   # local only, git-ignored
npm run dev                                              # builds content, applies migrations, serves http://localhost:8788
```

```bash
npm test                                                 # builds content, then node --test
```

Maintainer endpoints, locally:

```bash
curl -H "authorization: Bearer $(cut -d= -f2 .dev.vars)" "http://localhost:8788/api/admin/reports?outcome=fail"
```

## API

| Route | What it does |
|---|---|
| `POST /api/sessions` | A new anonymous participant; returns `{ token }`, the resume code |
| `GET`, `PUT /api/state` | Profile and progress (`Authorization: Bearer <token>`), at most 128 KB |
| `POST /api/reports` | Multipart: `report` (JSON) and up to 6 `photo` files. At most `MAX_REPORTS_PER_DAY` per participant |
| `GET /api/reports` | The participant's own reports |
| `DELETE /api/me` | Deletes the participant, their reports and photos |
| `GET /api/admin/reports?outcome=&test=&triage=` | Maintainers (`Bearer $ADMIN_TOKEN`): reports with profile, contact, photo links and an issue draft |
| `GET /api/admin/photos/<id>` | Maintainers: one photo |
| `PATCH /api/admin/reports/<id>` | Maintainers: `{ "triage": "filed", "issueUrl": "https://github.com/NativeCAM/NativeCAM/issues/N" }` |

## Deploying

nativecam.org is a Cloudflare Pages project deployed by direct upload. This site is a second Pages project, `nativecam-validate`, on the same account, with a D1 database and an R2 bucket. Steps 1–4 were done on 2026-11-28 (live at https://nativecam-validate.pages.dev); step 5 is the account owner's, in the dashboard. Every step that creates something on the account, costs money or touches DNS is the account owner's to do or approve.

**To redeploy:** `npm run deploy`.

1. **Create the database and bucket** (free tiers: D1 5 GB, R2 10 GB and no egress fees):
   ```bash
   wrangler d1 create nativecam-validate
   wrangler r2 bucket create nativecam-validate-photos
   ```
   Put the printed `database_id` in `wrangler.toml` (it isn't a secret).
2. **Apply the schema:** `wrangler d1 migrations apply nativecam-validate --remote`.
3. **Create the Pages project and deploy:** `wrangler pages project create nativecam-validate --production-branch main`, then `npm run deploy` (builds content, runs the tests, uploads `public/` and `functions/`). It's then live at `https://nativecam-validate.pages.dev`.
4. **Set the maintainer token** (never committed): `wrangler pages secret put ADMIN_TOKEN --project-name nativecam-validate`, a random value of 24 characters or more.
5. **Attach the sub-domain:** in the Cloudflare dashboard, Pages ▸ nativecam-validate ▸ Custom domains ▸ `validate.nativecam.org`. With nativecam.org's DNS on Cloudflare this adds the CNAME itself.
6. Link it from nativecam.org (the validation tutorial and /docs/validation/).

After a handbook change, redeploy with `npm run deploy`: the content is rebuilt from the repository.

## Privacy

The site says plainly what it stores (`#/privacy`). In short: no account, no cookies, no analytics; profile, progress and reports against a random code; contact details only if given; photos with their metadata removed; a button that deletes it all.

SPDX-License-Identifier: GPL-3.0-or-later
