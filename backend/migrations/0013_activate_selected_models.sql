UPDATE model_entries SET enabled = FALSE;
UPDATE model_entries SET enabled = TRUE, is_default = TRUE
WHERE provider = (SELECT value->>'provider' FROM platform_settings WHERE key = 'model_policy' LIMIT 1)
  AND model_id = (SELECT value->>'model' FROM platform_settings WHERE key = 'model_policy' LIMIT 1);
