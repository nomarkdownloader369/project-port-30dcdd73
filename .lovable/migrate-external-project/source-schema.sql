create type public.app_role as enum ('admin','moderator','user');
create type public.video_status as enum ('pending','under_review','approved','rejected');
create type public.video_quality as enum ('1080p','2K','4K');
create table public.profiles (id uuid primary key references auth.users(id) on delete cascade, username text not null, created_at timestamptz not null default now());
grant select on public.profiles to anon, authenticated;
grant update on public.profiles to authenticated;
grant all on public.profiles to service_role;
alter table public.profiles enable row level security;
create policy "Profiles are public" on public.profiles for select using (true);
create policy "Users update own profile" on public.profiles for update to authenticated using (auth.uid() = id) with check (auth.uid() = id);
create table public.user_roles (id uuid primary key default gen_random_uuid(), user_id uuid references auth.users(id) on delete cascade not null, role public.app_role not null, unique(user_id, role));
grant select on public.user_roles to authenticated;
grant all on public.user_roles to service_role;
alter table public.user_roles enable row level security;
create policy "Users see own roles" on public.user_roles for select to authenticated using (auth.uid() = user_id);
create function public.has_role(_user_id uuid, _role public.app_role) returns boolean language sql stable security definer set search_path = public as $$ select exists(select 1 from public.user_roles where user_id = _user_id and role = _role) $$;
revoke execute on function public.has_role(uuid, public.app_role) from public, anon;
grant execute on function public.has_role(uuid, public.app_role) to authenticated;
create table public.videos (id uuid primary key default gen_random_uuid(), user_id uuid not null references public.profiles(id) on delete cascade, embed_url text not null, title text not null, description text not null default '', category text not null, tags text[] not null default '{}', quality public.video_quality not null default '1080p', thumbnail_url text, status public.video_status not null default 'pending', rejection_reason text, views integer not null default 0, created_at timestamptz not null default now(), updated_at timestamptz not null default now());
grant select on public.videos to anon;
grant select, insert, update, delete on public.videos to authenticated;
grant all on public.videos to service_role;
alter table public.videos enable row level security;
create policy "Approved videos are public" on public.videos for select using(status = 'approved');
create policy "Owners see own videos" on public.videos for select to authenticated using(auth.uid() = user_id);
create policy "Moderators see all videos" on public.videos for select to authenticated using(public.has_role(auth.uid(),'admin') or public.has_role(auth.uid(),'moderator'));
create policy "Users submit own videos" on public.videos for insert to authenticated with check(auth.uid() = user_id);
create policy "Moderators update videos" on public.videos for update to authenticated using(public.has_role(auth.uid(),'admin') or public.has_role(auth.uid(),'moderator')) with check(public.has_role(auth.uid(),'admin') or public.has_role(auth.uid(),'moderator'));
create policy "Owners or admins delete videos" on public.videos for delete to authenticated using(auth.uid() = user_id or public.has_role(auth.uid(),'admin'));
create function public.videos_before_insert() returns trigger language plpgsql set search_path = public as $$ begin new.status := 'pending'; new.views := 0; new.rejection_reason := null; if new.embed_url !~* '^https://' then raise exception 'Embed URL must start with https://'; end if; if new.thumbnail_url is not null and new.thumbnail_url <> '' and new.thumbnail_url !~* '^https://' then raise exception 'Thumbnail URL must start with https://'; end if; if length(new.title) < 3 or length(new.title) > 150 then raise exception 'Title must be 3-150 characters'; end if; return new; end $$;
create trigger videos_before_insert before insert on public.videos for each row execute function public.videos_before_insert();
create function public.touch_updated_at() returns trigger language plpgsql set search_path = public as $$ begin new.updated_at := now(); return new; end $$;
create trigger videos_touch before update on public.videos for each row execute function public.touch_updated_at();
create index videos_status_created_idx on public.videos(status, created_at desc);
create index videos_user_idx on public.videos(user_id);
create function public.increment_views(_video_id uuid) returns void language sql security definer set search_path = public as $$ update public.videos set views = views + 1 where id = _video_id and status = 'approved'; $$;
revoke execute on function public.increment_views(uuid) from public;
grant execute on function public.increment_views(uuid) to anon, authenticated;
create table public.reports (id uuid primary key default gen_random_uuid(), video_id uuid not null references public.videos(id) on delete cascade, user_id uuid not null, reason text not null, resolved boolean not null default false, created_at timestamptz not null default now());
grant select, insert, update on public.reports to authenticated;
grant all on public.reports to service_role;
alter table public.reports enable row level security;
create policy "Users report videos" on public.reports for insert to authenticated with check(auth.uid() = user_id and resolved = false);
create policy "Moderators read reports" on public.reports for select to authenticated using(public.has_role(auth.uid(),'admin') or public.has_role(auth.uid(),'moderator'));
create policy "Moderators resolve reports" on public.reports for update to authenticated using(public.has_role(auth.uid(),'admin') or public.has_role(auth.uid(),'moderator'));
create function public.handle_new_user() returns trigger language plpgsql security definer set search_path = public as $$ begin insert into public.profiles(id,username) values(new.id,coalesce(nullif(new.raw_user_meta_data->>'username',''),split_part(new.email,'@',1),'user')); insert into public.user_roles(user_id,role) values(new.id,'user'); return new; end $$;
revoke execute on function public.handle_new_user() from public, anon, authenticated;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();
create table public.video_analyses (
  video_id uuid primary key references public.videos(id) on delete cascade,
  summary text not null default '',
  recommendation text not null default 'review',
  risk_level text not null default 'medium',
  signals jsonb not null default '[]'::jsonb,
  model text not null default '',
  analyzed_by uuid not null,
  created_at timestamptz not null default now()
);
grant select, insert, update on public.video_analyses to authenticated;
grant all on public.video_analyses to service_role;
alter table public.video_analyses enable row level security;
create policy "Moderators read analyses" on public.video_analyses for select to authenticated using (public.has_role(auth.uid(),'admin') or public.has_role(auth.uid(),'moderator'));
create policy "Moderators write analyses" on public.video_analyses for insert to authenticated with check ((public.has_role(auth.uid(),'admin') or public.has_role(auth.uid(),'moderator')) and analyzed_by = auth.uid());
create policy "Moderators update analyses" on public.video_analyses for update to authenticated using (public.has_role(auth.uid(),'admin') or public.has_role(auth.uid(),'moderator')) with check ((public.has_role(auth.uid(),'admin') or public.has_role(auth.uid(),'moderator')) and analyzed_by = auth.uid());

do $$ begin
if to_regtype('public.app_role') is null then create type public.app_role as enum ('admin','moderator','user'); end if;
if to_regtype('public.video_status') is null then create type public.video_status as enum ('pending','under_review','approved','rejected'); end if;
if to_regtype('public.video_quality') is null then create type public.video_quality as enum ('1080p','2K','4K'); end if;
end $$;

ALTER TABLE public.videos ADD COLUMN approved_by uuid, ADD COLUMN approved_at timestamptz;

CREATE OR REPLACE FUNCTION public.videos_guard_approval()
RETURNS trigger LANGUAGE plpgsql SET search_path TO 'public' AS $$
DECLARE via_action boolean := coalesce(current_setting('javwave.admin_approval', true), '') = 'on';
BEGIN
  IF new.status = 'approved' AND old.status IS DISTINCT FROM 'approved' THEN
    IF NOT via_action OR auth.uid() IS NULL OR NOT public.has_role(auth.uid(), 'admin') THEN
      RAISE EXCEPTION 'Only an administrator can approve and publish videos' USING ERRCODE = '42501';
    END IF;
    new.approved_by := auth.uid();
    new.approved_at := now();
  ELSIF new.status <> 'approved' THEN
    new.approved_by := NULL;
    new.approved_at := NULL;
  ELSIF new.approved_by IS DISTINCT FROM old.approved_by OR new.approved_at IS DISTINCT FROM old.approved_at THEN
    RAISE EXCEPTION 'Approval records cannot be edited' USING ERRCODE = '42501';
  END IF;
  RETURN new;
END $$;

CREATE TRIGGER videos_guard_approval BEFORE UPDATE ON public.videos
FOR EACH ROW EXECUTE FUNCTION public.videos_guard_approval();

CREATE OR REPLACE FUNCTION public.videos_guard_insert_approval()
RETURNS trigger LANGUAGE plpgsql SET search_path TO 'public' AS $$
BEGIN new.approved_by := NULL; new.approved_at := NULL; RETURN new; END $$;

CREATE TRIGGER videos_guard_insert_approval BEFORE INSERT ON public.videos
FOR EACH ROW EXECUTE FUNCTION public.videos_guard_insert_approval();

CREATE OR REPLACE FUNCTION public.approve_videos(_video_ids uuid[])
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE n integer;
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_role(auth.uid(), 'admin') THEN
    RAISE EXCEPTION 'Only an administrator can approve and publish videos' USING ERRCODE = '42501';
  END IF;
  PERFORM set_config('javwave.admin_approval', 'on', true);
  UPDATE public.videos SET status = 'approved', rejection_reason = NULL
    WHERE id = ANY(_video_ids) AND status <> 'approved';
  GET DIAGNOSTICS n = ROW_COUNT;
  PERFORM set_config('javwave.admin_approval', 'off', true);
  RETURN n;
END $$;

REVOKE ALL ON FUNCTION public.approve_videos(uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.approve_videos(uuid[]) TO authenticated;

CREATE OR REPLACE FUNCTION public.approve_videos(_video_ids uuid[])
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE n integer;
BEGIN
  IF auth.uid() IS NULL OR NOT public.has_role(auth.uid(), 'admin') OR coalesce(auth.role(), '') <> 'authenticated' THEN
    RAISE EXCEPTION 'Only an administrator can approve and publish videos' USING ERRCODE = '42501';
  END IF;
  IF coalesce(cardinality(_video_ids), 0) <> 1 OR _video_ids[1] IS NULL THEN
    RAISE EXCEPTION 'Each video requires individual administrator approval' USING ERRCODE = '22023';
  END IF;
  PERFORM set_config('javwave.admin_approval', 'on', true);
  UPDATE public.videos SET status = 'approved', rejection_reason = NULL
    WHERE id = _video_ids[1] AND status <> 'approved';
  GET DIAGNOSTICS n = ROW_COUNT;
  PERFORM set_config('javwave.admin_approval', 'off', true);
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION public.approve_videos(uuid[]) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.approve_videos(uuid[]) TO authenticated;

ALTER TYPE public.video_quality ADD VALUE IF NOT EXISTS 'Unknown';
CREATE TABLE public.video_preparation_drafts (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(), cloudfam_file_id bigint NOT NULL UNIQUE CHECK (cloudfam_file_id > 0),
 cloudfam_file_code text, original_filename text NOT NULL, source_metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
 metadata jsonb NOT NULL DEFAULT '[]'::jsonb, primary_language text NOT NULL DEFAULT 'en' CHECK (primary_language='en'),
 thumbnail_url text, playback_url text, verified_quality text CHECK (verified_quality IN ('1080p','2K','4K')),
 video_id uuid UNIQUE REFERENCES public.videos(id) ON DELETE RESTRICT, prepared_by uuid NOT NULL,
 status text NOT NULL DEFAULT 'processing' CHECK (status IN ('processing','ready','error','submitted')),
 error text, version integer NOT NULL DEFAULT 1, attempt_token uuid, last_attempt_at timestamptz,
 created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now()
);
GRANT SELECT ON public.video_preparation_drafts TO authenticated;
GRANT ALL ON public.video_preparation_drafts TO service_role;
ALTER TABLE public.video_preparation_drafts ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Administrators read private preparation drafts" ON public.video_preparation_drafts FOR SELECT TO authenticated USING (public.has_role(auth.uid(),'admin'));

CREATE FUNCTION public.preparation_valid_url(_url text) RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path=public AS $$
 SELECT _url IS NULL OR (length(_url)<=2048 AND _url ~ '^https://[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+(:443)?(/[^[:space:]<>]*)?$' AND _url !~* '^https://([0-9.]+|[^/]*\.(local|localhost|internal|test|invalid|example))(:443)?(/|$)');
$$;
CREATE FUNCTION public.preparation_validate_metadata(_metadata jsonb) RETURNS boolean LANGUAGE plpgsql IMMUTABLE SET search_path=public AS $$
DECLARE e jsonb; t jsonb; locales text[] := '{}';
BEGIN
 IF jsonb_typeof(_metadata) <> 'array' OR jsonb_array_length(_metadata)>20 THEN RETURN false; END IF;
 FOR e IN SELECT value FROM jsonb_array_elements(_metadata) LOOP
  IF jsonb_typeof(e)<>'object' OR NOT e ?& ARRAY['locale','title','description','category_id','category_label','tags','status'] OR (SELECT count(*) FROM jsonb_object_keys(e))<>7 THEN RETURN false; END IF;
  IF jsonb_typeof(e->'locale')<>'string' OR length(e->>'locale')>35 OR e->>'locale' !~ '^[a-z]{2,3}(-[A-Z][a-z]{3})?(-([A-Z]{2}|[0-9]{3}))?$' OR e->>'locale'=ANY(locales) THEN RETURN false; END IF;
  locales := array_append(locales,e->>'locale');
  IF jsonb_typeof(e->'title')<>'string' OR length(trim(e->>'title')) NOT BETWEEN 3 AND 150 OR jsonb_typeof(e->'description')<>'string' OR length(e->>'description')>3000 OR jsonb_typeof(e->'category_label')<>'string' OR length(e->>'category_label')>100 OR e->>'status' NOT IN ('generated','edited') THEN RETURN false; END IF;
  IF e->'category_id'<>'null'::jsonb AND (jsonb_typeof(e->'category_id')<>'string' OR e->>'category_id' NOT IN ('Japanese','JAV','Uncensored','HD','1080p','2K','4K','New','Popular','Trending')) THEN RETURN false; END IF;
  IF jsonb_typeof(e->'tags')<>'array' OR jsonb_array_length(e->'tags')>15 THEN RETURN false; END IF;
  FOR t IN SELECT value FROM jsonb_array_elements(e->'tags') LOOP IF jsonb_typeof(t)<>'string' OR length(trim(t #>> '{}')) NOT BETWEEN 1 AND 60 THEN RETURN false; END IF; END LOOP;
 END LOOP;
 RETURN true;
EXCEPTION WHEN OTHERS THEN RETURN false;
END $$;
ALTER TABLE public.video_preparation_drafts ADD CONSTRAINT preparation_metadata_valid CHECK (public.preparation_validate_metadata(metadata)), ADD CONSTRAINT preparation_playback_valid CHECK (public.preparation_valid_url(playback_url)), ADD CONSTRAINT preparation_thumbnail_valid CHECK (public.preparation_valid_url(thumbnail_url));

CREATE FUNCTION public.manage_video_preparation(_action text, _payload jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE d public.video_preparation_drafts; en jsonb; vid uuid; incoming jsonb; token uuid; file_id bigint;
BEGIN
 IF auth.uid() IS NULL OR coalesce(auth.role(),'')<>'authenticated' OR NOT public.has_role(auth.uid(),'admin') THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501'; END IF;
 IF _action='claim' THEN
  file_id := (_payload->>'file_id')::bigint;
  PERFORM pg_advisory_xact_lock(hashtext('javwave.preparation.' || auth.uid()::text));
  SELECT * INTO d FROM public.video_preparation_drafts WHERE cloudfam_file_id=file_id FOR UPDATE;
  IF d.video_id IS NOT NULL THEN RETURN to_jsonb(d); END IF;
  IF d.id IS NOT NULL AND NOT coalesce((_payload->>'confirmed')::boolean,false) THEN RETURN to_jsonb(d); END IF;
  IF EXISTS (SELECT 1 FROM public.video_preparation_drafts WHERE prepared_by=auth.uid() AND status='processing' AND last_attempt_at>now()-interval '15 minutes') THEN RAISE EXCEPTION 'A preparation is already running; do not retry it' USING ERRCODE='55000'; END IF;
  IF d.last_attempt_at>now()-interval '60 seconds' OR (SELECT count(*) FROM public.video_preparation_drafts WHERE prepared_by=auth.uid() AND last_attempt_at>now()-interval '1 minute')>=10 THEN RAISE EXCEPTION 'Preparation rate limit: wait one minute' USING ERRCODE='54000'; END IF;
  token := gen_random_uuid();
  IF d.id IS NULL THEN
   INSERT INTO public.video_preparation_drafts(cloudfam_file_id,cloudfam_file_code,original_filename,source_metadata,prepared_by,attempt_token,last_attempt_at)
    VALUES(file_id,left(_payload->>'file_code',500),left(_payload->>'filename',500),_payload->'source',auth.uid(),token,now()) RETURNING * INTO d;
  ELSE
   UPDATE public.video_preparation_drafts SET status='processing',error=NULL,attempt_token=token,last_attempt_at=now(),prepared_by=auth.uid(),version=version+1,updated_at=now() WHERE id=d.id RETURNING * INTO d;
  END IF;
  RETURN to_jsonb(d);
 END IF;
 SELECT * INTO d FROM public.video_preparation_drafts WHERE id=(_payload->>'id')::uuid FOR UPDATE;
 IF d.id IS NULL THEN RAISE EXCEPTION 'Draft not found'; END IF;
 IF d.video_id IS NOT NULL THEN
  IF _action='submit' THEN RETURN to_jsonb(d); END IF;
  RAISE EXCEPTION 'Submitted draft is locked';
 END IF;
 IF _action='finish' OR _action='fail' THEN
  IF d.attempt_token IS DISTINCT FROM (_payload->>'token')::uuid OR d.status<>'processing' THEN RAISE EXCEPTION 'Preparation attempt changed'; END IF;
  IF _action='finish' THEN
   incoming := _payload->'metadata';
   IF NOT public.preparation_validate_metadata(incoming) THEN RAISE EXCEPTION 'Invalid generated metadata'; END IF;
   SELECT d.metadata || coalesce(jsonb_agg(e),'[]'::jsonb) INTO incoming FROM jsonb_array_elements(incoming) e WHERE NOT EXISTS (SELECT 1 FROM jsonb_array_elements(d.metadata) old WHERE old->>'locale'=e->>'locale');
   UPDATE public.video_preparation_drafts SET metadata=incoming,status='ready',error=NULL,attempt_token=NULL,version=version+1,updated_at=now() WHERE id=d.id RETURNING * INTO d;
  ELSE
   UPDATE public.video_preparation_drafts SET status='error',error=left(_payload->>'error',500),attempt_token=NULL,version=version+1,updated_at=now() WHERE id=d.id RETURNING * INTO d;
  END IF;
 ELSIF _action='save' THEN
  IF d.status='processing' OR d.version<>(_payload->>'version')::integer THEN RAISE EXCEPTION 'Draft changed; reload before saving'; END IF;
  IF NOT public.preparation_validate_metadata(_payload->'metadata') THEN RAISE EXCEPTION 'Invalid metadata'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(d.metadata) old WHERE NOT EXISTS (SELECT 1 FROM jsonb_array_elements(_payload->'metadata') e WHERE old->>'locale'=e->>'locale')) THEN RAISE EXCEPTION 'Existing translations cannot be removed'; END IF;
  SELECT coalesce(jsonb_agg(e || jsonb_build_object('status','edited')),'[]'::jsonb) INTO incoming FROM jsonb_array_elements(_payload->'metadata') e;
  UPDATE public.video_preparation_drafts SET metadata=incoming,playback_url=nullif(_payload->>'playback_url',''),thumbnail_url=nullif(_payload->>'thumbnail_url',''),status='ready',error=NULL,version=version+1,updated_at=now() WHERE id=d.id RETURNING * INTO d;
 ELSIF _action='submit' THEN
  IF d.status<>'ready' OR d.version<>(_payload->>'version')::integer THEN RAISE EXCEPTION 'Save a ready draft before submitting'; END IF;
  SELECT e INTO en FROM jsonb_array_elements(d.metadata) e WHERE e->>'locale'='en';
  IF en IS NULL OR en->'category_id'='null'::jsonb OR d.playback_url IS NULL OR NOT public.preparation_valid_url(d.playback_url) THEN RAISE EXCEPTION 'English category and public HTTPS playback URL required'; END IF;
  INSERT INTO public.videos(user_id,embed_url,title,description,category,tags,thumbnail_url,quality)
   VALUES(auth.uid(),d.playback_url,en->>'title',en->>'description',en->>'category_id',ARRAY(SELECT jsonb_array_elements_text(en->'tags')),d.thumbnail_url,coalesce(d.verified_quality,'Unknown')::public.video_quality) RETURNING id INTO vid;
  IF (SELECT status FROM public.videos WHERE id=vid)<>'pending' THEN RAISE EXCEPTION 'Submission must be pending'; END IF;
  UPDATE public.video_preparation_drafts SET video_id=vid,status='submitted',version=version+1,updated_at=now() WHERE id=d.id RETURNING * INTO d;
 ELSE RAISE EXCEPTION 'Unsupported preparation action'; END IF;
 RETURN to_jsonb(d);
END $$;
REVOKE ALL ON FUNCTION public.manage_video_preparation(text,jsonb) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.manage_video_preparation(text,jsonb) TO authenticated;

CREATE FUNCTION public.claim_video_preparation(_payload jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE d public.video_preparation_drafts; result jsonb;
BEGIN
 IF auth.uid() IS NULL OR coalesce(auth.role(),'')<>'authenticated' OR NOT public.has_role(auth.uid(),'admin') THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501'; END IF;
 PERFORM pg_advisory_xact_lock(hashtext('javwave.file.' || (_payload->>'file_id')));
 SELECT * INTO d FROM public.video_preparation_drafts WHERE cloudfam_file_id=(_payload->>'file_id')::bigint;
 IF d.id IS NOT NULL AND (d.video_id IS NOT NULL OR NOT coalesce((_payload->>'confirmed')::boolean,false)) THEN RETURN jsonb_build_object('draft',to_jsonb(d),'claimed',false); END IF;
 result := public.manage_video_preparation('claim',_payload);
 RETURN jsonb_build_object('draft',result,'claimed',true);
END $$;
REVOKE ALL ON FUNCTION public.claim_video_preparation(jsonb) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.claim_video_preparation(jsonb) TO authenticated;