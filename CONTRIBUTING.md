# Contributing to CarryBee CRM

This repository is maintained for CarryBee's internal CRM deployment. Coordinate
changes with the repository maintainers and follow the review process configured
in GitHub; repository and team URLs are intentionally not hard-coded here.

## Local development

```bash
git clone <repository-url-provided-by-a-maintainer>
cd Whats-app-CRM
cp .env.local.example .env.local  # configure Supabase and Meta credentials
npm install
npm run dev
```

See [`docs/`](./docs/README.md) for Supabase, WhatsApp, deployment, and
troubleshooting guidance. Do not commit secrets, production exports, or real
merchant data.

## Changes

- Keep changes scoped to the requested issue or task.
- Add or update tests for behavior changes.
- Run the relevant checks documented in `package.json` before requesting review.
- Include migration and deployment impact in the pull request description.

## Reporting bugs and security issues

Use the repository's GitHub issue forms for non-sensitive bugs. Never post
credentials, customer data, or vulnerability details publicly. Use the private
vulnerability reporting feature in the repository's **Security** tab; maintainers
must enable it in repository settings.
