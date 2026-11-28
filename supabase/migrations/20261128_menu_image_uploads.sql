-- =====================================================================
-- WAFRA (وفرة) — Partner menu image uploads
-- Creates a public Storage bucket for meal photos and RLS policies that
-- let a signed-in partner manage only files inside their own folder.
-- Safe to re-run.
-- =====================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'menu-images',
  'menu-images',
  true,
  5 * 1024 * 1024,
  array['image/jpeg', 'image/png', 'image/webp']::text[]
)
on conflict (id) do update
set public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

-- Public read so menu photos can be shown on public business pages.
drop policy if exists "wafra_menu_images_public_read" on storage.objects;
create policy "wafra_menu_images_public_read"
on storage.objects for select to public
using (bucket_id = 'menu-images');

-- Partners may add/replace/remove photos only under /<their partner id>/.
drop policy if exists "wafra_menu_images_partner_insert" on storage.objects;
create policy "wafra_menu_images_partner_insert"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'menu-images'
  and (storage.foldername(name))[1] = public.my_partner_id()::text
);

drop policy if exists "wafra_menu_images_partner_update" on storage.objects;
create policy "wafra_menu_images_partner_update"
on storage.objects for update to authenticated
using (
  bucket_id = 'menu-images'
  and (storage.foldername(name))[1] = public.my_partner_id()::text
)
with check (
  bucket_id = 'menu-images'
  and (storage.foldername(name))[1] = public.my_partner_id()::text
);

drop policy if exists "wafra_menu_images_partner_delete" on storage.objects;
create policy "wafra_menu_images_partner_delete"
on storage.objects for delete to authenticated
using (
  bucket_id = 'menu-images'
  and (storage.foldername(name))[1] = public.my_partner_id()::text
);
