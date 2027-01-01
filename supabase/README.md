# Supabase

Supabase provides the PostgreSQL database and Google-only Auth for the DHIRA backend (`infra/render.yaml`). Database migrations live in `backend/migrations/`.

`config.jsonc` is only for local development with the Supabase CLI (`supabase start`); it contains no secrets. Local CLI state such as `.temp/` and files with secrets should stay untracked (see `.gitignore`).
