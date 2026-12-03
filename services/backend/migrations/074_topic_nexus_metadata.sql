-- Quiz selection and topic maintenance depend on a column some legacy databases lack.
ALTER TABLE topics ADD COLUMN IF NOT EXISTS nexus_metadata jsonb DEFAULT '{}'::jsonb;
