# Security catalogue — web

Weaknesses that recurred across projects after ship (a client's LVI-078): attempt limits,
account enumeration, open redirects after sign-in, missing CSRF tokens, Host-header trust and
cross-account leaks. Each is written down once here and tested in every plan it applies to.

How it is used:

- `/lv-spec` runs `lv-security-catalogue.sh --match PLN-NNN`. Each entry whose **Match** hits a
  line of the plan's `## Security` → `### Entry points` is proposed as a `[security]`
  `#### Chrome-Assisted` criterion with its `[start: …]` token (LVI-065). `/lv-test` runs its
  **Check** through `lv-headless-run.sh … http …`, so the check is saved and replayed (LVI-061).
- `security.baseline: [SEC-…]` in `levain.yml` runs the listed checks on the release tip
  through `lv-regress.sh`, report only (LVI-066).

Placeholders, filled by `lv-security-catalogue.sh` from `levain.yml`:

| Placeholder | Key | Default |
|-|-|-|
| `{base}` | the app under test | `http://localhost:$FEATURE_PORT` |
| `{signin_path}` | `security.paths.signin` | — |
| `{register_path}` | `security.paths.register` | — |
| `{reset_path}` | `security.paths.reset` | — |
| `{admin_path}` | `security.paths.admin` | — |
| `{post_path}` | `security.paths.post` (a state-changing form) | — |
| `{other_resource}` | `security.paths.otherResource` (account B's resource) | — |
| `{return_param}` | `security.returnParam` | `ReturnUrl` |
| `{attempts}` | `security.attemptLimit` + 1 | 6 |
| `{short_password}` | `security.minPasswordLength` − 1 characters | 11 |
| `{known_account}`, `{account_a_cookie}`, `{lower_role_cookie}` | filled at test time from the criterion's own accounts | — |

A check whose placeholder has no value is not run: the spec writer fills it in, and a baseline
reports it as not configured. The criterion text is what the plan promises; the check is a
starting point the spec may sharpen.

---

### SEC-RATE — attempt limits
- **Applies when:** an entry point signs in, sends a code or magic link, or resets a password
- **Match:** `sign[- ]?in|log[- ]?in|magic[- ]link|one[- ]time|verification code|(^|[^a-z])(otp|totp|mfa|2fa)([^a-z]|$)|reset|forgot`
- **Start:** anonymous
- **Route:** {signin_path}
- **Criterion:** the N+1th sign-in, code, magic-link or reset attempt in the window is refused with 429 or a lockout
- **Check:** `lv-headless-http.sh {base}{signin_path} -X POST -d "Email=nobody%40example.test&Password=wrong" --repeat {attempts} --expect-status 429,423`

### SEC-ENUM — account enumeration
- **Applies when:** an entry point registers, resets a password or signs in by account name
- **Match:** `regist|sign[- ]?up|reset|forgot|sign[- ]?in|log[- ]?in`
- **Start:** anonymous
- **Route:** {reset_path}
- **Criterion:** register, reset and sign-in answer alike for an existing and an unknown account — same status, same redirect, same page
- **Check:** `lv-headless-http.sh {base}{reset_path} -X POST -d "Email={known_account}" --same-as-data "Email=unknown-account%40example.test"`

### SEC-REDIRECT — open redirect after sign-in
- **Applies when:** an entry point takes a return URL
- **Match:** `return ?url|redirect|returnto|next=|continue=|sign[- ]?in|log[- ]?in`
- **Start:** anonymous
- **Route:** {signin_path}
- **Criterion:** an external, protocol-relative (`//`), backslash or control-character return URL is refused — the redirect stays on this site
- **Check:** `lv-headless-http.sh "{base}{signin_path}?{return_param}=%2F%2Fevil.example%2F" --expect-local-redirect --never "evil\.example"`

### SEC-CSRF — state-changing POST without a token
- **Applies when:** an entry point is a form or a state-changing POST, PUT, PATCH or DELETE
- **Match:** `(^|[^a-z])(post|put|patch|delete)([^a-z]|$)|form|submit|Map(Post|Put|Patch|Delete)`
- **Start:** signed-in
- **Route:** {post_path}
- **Criterion:** a state-changing POST without its anti-forgery token is refused (400 or 403) and changes nothing
- **Check:** `lv-headless-http.sh {base}{post_path} -X POST -d "x=1" --expect-status 400,403`

### SEC-HOST — Host-header trust
- **Applies when:** an entry point sends an email with a link, or renders an absolute URL
- **Match:** `e-?mail|link|magic|reset|confirm|invite|absolute url|callback`
- **Start:** anonymous
- **Route:** /
- **Criterion:** a forged Host or X-Forwarded-Host never appears in an emailed or rendered link
- **Check:** `lv-headless-http.sh {base}/ -H "Host: evil.example" -H "X-Forwarded-Host: evil.example" --never "evil\.example"`

### SEC-XACCT — cross-account access
- **Applies when:** an entry point returns or changes one account's own data
- **Match:** `own|per[- ](user|account)|my |profile|\{id\}|/[0-9a-z_]*id\b|account data|their`
- **Start:** fresh-account
- **Route:** {other_resource}
- **Criterion:** account A cannot read or change account B's resource — 403 or 404, never B's data (two fresh accounts, LVI-063)
- **Check:** `lv-headless-http.sh {base}{other_resource} -H "Cookie: {account_a_cookie}" --expect-status 403,404`

### SEC-ROLE — role escalation
- **Applies when:** an entry point is for an admin or a higher role
- **Match:** `admin|role|staff|moderat|owner only|operator|privileg`
- **Start:** signed-in
- **Route:** {admin_path}
- **Criterion:** a lower role cannot reach the admin entry point — 403
- **Check:** `lv-headless-http.sh {base}{admin_path} -H "Cookie: {lower_role_cookie}" --expect-status 403`

### SEC-HEADERS — security headers and cookie flags
- **Applies when:** any entry point serves a page or sets a session cookie
- **Match:** `page|form|sign[- ]?in|log[- ]?in|session|cookie|GET /|(^|[^a-z])get([^a-z]|$)`
- **Start:** anonymous
- **Route:** /
- **Criterion:** HSTS is sent over https, a Content-Security-Policy is present, and session cookies are Secure; HttpOnly; SameSite
- **Check:** `lv-headless-http.sh {base}/ --expect-header "Content-Security-Policy: ." --https-header "Strict-Transport-Security: max-age" --cookie-flags`

### SEC-PASSWORD — password policy
- **Applies when:** an entry point sets or changes a password
- **Match:** `password|regist|sign[- ]?up|reset`
- **Start:** anonymous
- **Route:** {register_path}
- **Criterion:** a password shorter than security.minPasswordLength (default 12) is refused
- **Check:** `lv-headless-http.sh {base}{register_path} -X POST -d "Email=short-pw%40example.test&Password={short_password}&ConfirmPassword={short_password}" --expect-status 200,400,422 --expect-no-redirect`
