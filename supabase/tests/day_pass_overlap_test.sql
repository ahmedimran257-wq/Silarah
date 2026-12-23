-- Real service RPCs, both arrival orders and both directions of revocation.
BEGIN;
SELECT '1..1';
SET LOCAL request.jwt.claim.role = 'service_role';
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
DO $mixed$
DECLARE
  u uuid;
  t bigint:=floor(extract(epoch FROM now())*1000)-60000;
  plans text[]:=ARRAY['silarah_monthly:monthly','silarah_three_month:three-month'];
  p text;
  price int;
  term timestamptz;
  w record;
  first_day boolean;
  refund_day boolean;
BEGIN
  FOREACH p IN ARRAY plans LOOP
    price:=CASE WHEN p=plans[1] THEN 299 ELSE 749 END;
    term:=now()+CASE WHEN price=299 THEN interval '1 month' ELSE interval '3 months' END;
    FOREACH first_day IN ARRAY ARRAY[true,false] LOOP
      FOREACH refund_day IN ARRAY ARRAY[true,false] LOOP
        u:=gen_random_uuid();
        INSERT INTO auth.users(id) VALUES(u);
        INSERT INTO public.users(id,email,gender,country_code)
          VALUES (u,u||'@qa.silarah.com','male','IN');
        IF first_day THEN
          PERFORM public.apply_day_pass(u,u||'-day','INITIAL_PURCHASE',t,t,t+86400000);
        END IF;
        PERFORM public.apply_revenuecat_subscription_and_minutes(u,u||'-buy','INITIAL_PURCHASE',
          t+1000,'active',term,p,'INR',price,term,NULL,u||'-rec',t);
        IF NOT first_day THEN
          PERFORM public.apply_day_pass(u,u||'-day','INITIAL_PURCHASE',t+2000,t,t+86400000);
        END IF;
        SELECT * INTO STRICT w FROM private.call_wallet_state(u,true);
        -- Existing renewing plans have a ten-minute webhook buffer. A pass adds no time.
        IF w.available_minutes IS DISTINCT FROM 30 OR w.included_granted IS DISTINCT FROM 30 OR
          (SELECT ends_at FROM private.admin_paid_access WHERE user_id=u) IS DISTINCT FROM term+interval '10 minutes' OR
          private.current_premium_expiry(u) IS DISTINCT FROM term+interval '10 minutes'
          THEN RAISE EXCEPTION 'overlap failed for %',p; END IF;
        IF refund_day THEN
          PERFORM public.apply_day_pass(u,u||'-day','REFUND',t+3000,t,NULL);
          IF private.current_premium_expiry(u) IS DISTINCT FROM term+interval '10 minutes' OR
            (SELECT available_minutes FROM private.call_wallet_state(u,true)) IS DISTINCT FROM 30
            THEN RAISE EXCEPTION 'recurring access lost for %',p; END IF;
        ELSE
          PERFORM public.apply_revenuecat_subscription_and_minutes(u,u||'-refund','REFUND',
            t+3000,'none',NULL,p,'INR',-price,now(),NULL,u||'-rec',t);
          SELECT * INTO STRICT w FROM private.call_wallet_state(u,true);
          IF NOT public.has_active_premium(u) OR w.available_minutes IS DISTINCT FROM 0 OR
            private.current_premium_expiry(u) IS DISTINCT FROM to_timestamp((t+86400000)/1000.0)
            THEN RAISE EXCEPTION 'pass did not survive % refund or retained included minutes',p; END IF;
        END IF;
      END LOOP;
    END LOOP;
  END LOOP;
END;
$mixed$;
SELECT 'PASS: 8 mixed day pass and recurring purchases, monthly and quarterly, either revoked first' AS result;
SELECT 'ok 1 - day pass overlap' AS tap;
ROLLBACK;
