# Setup Shortspan CLI

Installs the [Shortspan](https://shortspan.dev) CLI on a GitHub Actions runner,
verifies its SHA-256 checksum, and signs it in. Later steps then inject
credentials into one process at a time. A secret's value is never printed,
never written to disk and never exported to the job's environment.

```yaml
- uses: shortspan-dev/setup-shortspan@v1
  with:
    token: ${{ secrets.SHORTSPAN_TOKEN }}
    organization: acme
    project: web-production

- run: shortspan run "Laravel Production" -- php artisan migrate --force
```

## Why use a broker in CI

A repository secret is a copy of the credential that GitHub holds forever,
and every workflow that can read it holds it too. With Shortspan the
repository holds only a token. That token can be scoped to `secrets:read`,
revoked in one place, and every fetch it makes is recorded in the project's
audit log.

## Setup

1. Create a token that can inject secrets but not reveal them:

   ```sh
   shortspan token create github-actions --abilities secrets:read
   ```

2. Save it as a repository secret named `SHORTSPAN_TOKEN`
   (Settings > Secrets and variables > Actions).

3. Add the step above. Find your slugs with `shortspan org list` and
   `shortspan project list`.

## Inputs

| Input          | Default                 | Description                                                                 |
| -------------- | ----------------------- | --------------------------------------------------------------------------- |
| `version`      | `latest`                | CLI version, such as `1.3.2`. Pin it for reproducible builds.               |
| `token`        |                         | Shortspan API token. Exported as `SHORTSPAN_TOKEN` for the rest of the job, and masked in logs. Leave empty to install the CLI only. |
| `organization` |                         | Organization slug to make active. Requires `token`.                         |
| `project`      |                         | Project slug to make active. Requires `token` and `organization`.           |
| `host`         | `https://shortspan.dev` | Your Shortspan deployment, if self-hosted.                                  |

## Outputs

| Output    | Description                          |
| --------- | ------------------------------------ |
| `version` | The CLI version installed.           |
| `path`    | Absolute path of the installed binary. |

## Using secrets in later steps

```yaml
# A whole secret group, as environment variables, for one command
- run: shortspan run "Node Staging" -- npm run deploy

# One secret, for one command
- run: shortspan secret run DATABASE_URL -- ./bin/smoke-test

# AWS credentials for one command (the token also needs aws:inject)
- run: shortspan aws deploy-role --exec "aws s3 sync dist/ s3://acme-web"
```

## Runners

Works on `ubuntu-*`, `macos-*` and `windows-*` runners, x64 and arm64. There
is no Windows arm64 build. Each job gets its own CLI configuration under
`$RUNNER_TEMP`, so a self-hosted runner never carries one job's project into
the next.

## Security

- The download is checked against the release's published `checksums.txt`
  before it is unpacked. On a mismatch, nothing is installed.
- Inputs reach the script as environment variables, never as interpolated
  shell text.
- The token is masked before it is written anywhere.
