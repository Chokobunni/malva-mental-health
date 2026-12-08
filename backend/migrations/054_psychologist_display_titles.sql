-- Use the verified profession to add a display title to existing psychologists.
UPDATE users AS u
SET display_name = rtrim(btrim(u.display_name), ', ') || ', Psikolog'
FROM professional_credentials AS pc
WHERE pc.user_id = u.id
  AND u.role = 'professional'
  AND u.disabled_at IS NULL
  AND pc.verification_status = 'VERIFIED'
  AND pc.specialization = 'M.Psi'
  AND u.display_name ~ '[^[:space:],]'
  AND u.display_name !~* '\mpsikolog\M';
