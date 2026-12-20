-- Supabase Setup SQL for Pocket Stall Secured Ad Links
-- Run this once in your Supabase Dashboard -> SQL Editor.
-- Keeps every seller's private data local/encrypted; only active ad listings
-- (photos, names, prices, stock, and seller contact phone/email) are published.

create extension if not exists pgcrypto;

create table if not exists public.published_ads (
  slug text primary key check (char_length(slug) >= 12 and slug ~ '^[a-zA-Z0-9_-]+$'),
  owner_token_hash text not null,
  title text not null default 'Available Items For Sale',
  currency text not null default 'R',
  contact_phone text not null default '',
  contact_email text not null default '',
  items jsonb not null default '[]'::jsonb,
  is_active boolean not null default true,
  updated_at timestamptz not null default now()
);

-- Lock down direct table access completely (all access goes through RPCs below)
alter table public.published_ads enable row level security;
revoke all on table public.published_ads from anon, authenticated;

-- Public read-only fetch for ONE exact active slug (never leaks owner_token_hash)
create or replace function public.get_published_ad(p_slug text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  rec public.published_ads%rowtype;
begin
  select * into rec
  from public.published_ads
  where slug = p_slug and is_active = true;

  if not found then
    return null;
  end if;

  return jsonb_build_object(
    'slug', rec.slug,
    'title', rec.title,
    'currency', rec.currency,
    'contact_phone', rec.contact_phone,
    'contact_email', rec.contact_email,
    'items', rec.items,
    'is_active', rec.is_active,
    'updated_at', rec.updated_at
  );
end;
$$;

-- Owner-verified create / update
create or replace function public.upsert_published_ad(
  p_slug text,
  p_owner_token text,
  p_title text,
  p_currency text,
  p_contact_phone text,
  p_contact_email text,
  p_items jsonb,
  p_is_active boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hash text;
  v_existing_hash text;
begin
  if p_slug is null or char_length(p_slug) < 12 or p_slug !~ '^[a-zA-Z0-9_-]+$' then
    raise exception 'Invalid ad slug';
  end if;
  if p_owner_token is null or char_length(p_owner_token) < 16 then
    raise exception 'Invalid owner token';
  end if;

  v_hash := encode(digest(p_owner_token, 'sha256'), 'hex');

  select owner_token_hash into v_existing_hash
  from public.published_ads
  where slug = p_slug;

  if v_existing_hash is not null and v_existing_hash <> v_hash then
    raise exception 'Unauthorized: owner token does not match this ad link';
  end if;

  insert into public.published_ads (
    slug, owner_token_hash, title, currency, contact_phone, contact_email, items, is_active, updated_at
  )
  values (
    p_slug,
    v_hash,
    coalesce(nullif(trim(p_title), ''), 'Available Items For Sale'),
    coalesce(nullif(trim(p_currency), ''), 'R'),
    coalesce(trim(p_contact_phone), ''),
    coalesce(trim(p_contact_email), ''),
    coalesce(p_items, '[]'::jsonb),
    coalesce(p_is_active, true),
    now()
  )
  on conflict (slug) do update set
    title = excluded.title,
    currency = excluded.currency,
    contact_phone = excluded.contact_phone,
    contact_email = excluded.contact_email,
    items = excluded.items,
    is_active = excluded.is_active,
    updated_at = now();

  return jsonb_build_object(
    'ok', true,
    'slug', p_slug,
    'is_active', coalesce(p_is_active, true),
    'updated_at', now()
  );
end;
$$;

-- Owner-verified pause / resume
create or replace function public.set_published_ad_active(
  p_slug text,
  p_owner_token text,
  p_is_active boolean
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hash text;
  v_updated int;
begin
  v_hash := encode(digest(coalesce(p_owner_token, ''), 'sha256'), 'hex');
  update public.published_ads
  set is_active = coalesce(p_is_active, false), updated_at = now()
  where slug = p_slug and owner_token_hash = v_hash;

  get diagnostics v_updated = row_count;
  if v_updated = 0 then
    raise exception 'Not found or unauthorized';
  end if;

  return jsonb_build_object('ok', true, 'slug', p_slug, 'is_active', coalesce(p_is_active, false));
end;
$$;

-- Owner-verified delete
create or replace function public.delete_published_ad(
  p_slug text,
  p_owner_token text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_hash text;
  v_deleted int;
begin
  v_hash := encode(digest(coalesce(p_owner_token, ''), 'sha256'), 'hex');
  delete from public.published_ads
  where slug = p_slug and owner_token_hash = v_hash;

  get diagnostics v_deleted = row_count;
  if v_deleted = 0 then
    raise exception 'Not found or unauthorized';
  end if;

  return jsonb_build_object('ok', true, 'deleted', true);
end;
$$;

grant execute on function public.get_published_ad(text) to anon, authenticated;
grant execute on function public.upsert_published_ad(text, text, text, text, text, text, jsonb, boolean) to anon, authenticated;
grant execute on function public.set_published_ad_active(text, text, boolean) to anon, authenticated;
grant execute on function public.delete_published_ad(text, text) to anon, authenticated;