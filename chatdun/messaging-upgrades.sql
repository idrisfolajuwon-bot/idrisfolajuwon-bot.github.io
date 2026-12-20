-- CHATDUN messaging upgrades applied to Supabase project fgkylbebokqcviqcbmoi.
-- Adds document messages, edit timestamps, and per-user emoji reactions.
-- Document storage is private; access is granted only to members of the message conversation.

alter table public.chatdun_messages
  add column if not exists edited_at timestamptz;

alter table public.chatdun_messages
  drop constraint if exists chatdun_messages_message_type_check;
alter table public.chatdun_messages
  add constraint chatdun_messages_message_type_check
  check (message_type = any (array['text','voice','image','video','document']::text[]));

create table if not exists public.chatdun_message_reactions (
  id uuid primary key default gen_random_uuid(),
  message_id uuid not null references public.chatdun_messages(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  emoji text not null check (emoji = any (array['👍','❤️','😂','😮','😢','🙏']::text[])),
  created_at timestamptz not null default now(),
  constraint chatdun_message_reactions_unique unique (message_id,user_id,emoji)
);
create index if not exists chatdun_message_reactions_message_idx
  on public.chatdun_message_reactions(message_id);
alter table public.chatdun_message_reactions enable row level security;
alter table public.chatdun_message_reactions replica identity full;

drop policy if exists "CHATDUN members read message reactions" on public.chatdun_message_reactions;
create policy "CHATDUN members read message reactions"
on public.chatdun_message_reactions for select to authenticated
using (exists (
  select 1 from public.chatdun_messages m
  where m.id=message_id and private.chatdun_is_member(m.conversation_id)
));

drop policy if exists "CHATDUN users add their own reactions" on public.chatdun_message_reactions;
create policy "CHATDUN users add their own reactions"
on public.chatdun_message_reactions for insert to authenticated
with check (user_id=(select auth.uid()) and exists (
  select 1 from public.chatdun_messages m
  where m.id=message_id and m.deleted_for_everyone_at is null
    and private.chatdun_is_member(m.conversation_id)
));

drop policy if exists "CHATDUN users remove their own reactions" on public.chatdun_message_reactions;
create policy "CHATDUN users remove their own reactions"
on public.chatdun_message_reactions for delete to authenticated
using (user_id=(select auth.uid()) and exists (
  select 1 from public.chatdun_messages m
  where m.id=message_id and private.chatdun_is_member(m.conversation_id)
));

grant select,insert,delete on public.chatdun_message_reactions to authenticated;

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values (
 'chatdun-documents','chatdun-documents',false,15728640,
 array[
  'application/pdf','application/msword',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'application/vnd.ms-excel','application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'application/vnd.ms-powerpoint','application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'text/plain','text/csv'
 ]
)
on conflict (id) do update set
 public=false,file_size_limit=15728640,
 allowed_mime_types=excluded.allowed_mime_types;

drop policy if exists "CHATDUN members read shared documents" on storage.objects;
create policy "CHATDUN members read shared documents"
on storage.objects for select to authenticated
using (
 bucket_id='chatdun-documents'
 and exists (
  select 1 from public.chatdun_messages m
  where m.media_path=objects.name and m.message_type='document'
    and m.deleted_for_everyone_at is null
    and private.chatdun_is_member(m.conversation_id)
 )
);

drop policy if exists "CHATDUN members upload own documents" on storage.objects;
create policy "CHATDUN members upload own documents"
on storage.objects for insert to authenticated
with check (
 bucket_id='chatdun-documents'
 and (storage.foldername(name))[2]=(select auth.uid())::text
 and private.chatdun_is_member(((storage.foldername(name))[1])::uuid)
);

drop policy if exists "CHATDUN users delete own shared documents" on storage.objects;
create policy "CHATDUN users delete own shared documents"
on storage.objects for delete to authenticated
using (
 bucket_id='chatdun-documents'
 and (storage.foldername(name))[2]=(select auth.uid())::text
 and private.chatdun_is_member(((storage.foldername(name))[1])::uuid)
);

do $$
begin
 if exists(select 1 from pg_publication where pubname='supabase_realtime')
 and not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='chatdun_message_reactions') then
  alter publication supabase_realtime add table public.chatdun_message_reactions;
 end if;
end $$;
