-- A pairing receipt is independent of the secret and of used_at (also set on withdrawal).
ALTER TABLE enrollment_codes
    ADD COLUMN pairing_id uuid UNIQUE,
    ADD COLUMN redeemed_device_id uuid REFERENCES devices(id);

-- A stale confirmation cannot retire a subsequent sign-in. Include credential issuance
-- by an older instance during a rolling upgrade. The revision carries no authority.
ALTER TABLE devices ADD COLUMN revision uuid NOT NULL DEFAULT gen_random_uuid();

CREATE FUNCTION renew_device_revision() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    UPDATE devices SET revision = gen_random_uuid()
    WHERE id = NEW.device_id AND org_id = NEW.org_id AND revoked_at IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'inactive device';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER device_revision AFTER INSERT ON device_tokens
    FOR EACH ROW EXECUTE FUNCTION renew_device_revision();
