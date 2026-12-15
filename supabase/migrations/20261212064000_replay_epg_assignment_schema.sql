-- Recover the TV guide assignment table on fresh installations. Older
-- deployments received this schema before Firebase Admin was added.
do $$
begin
  if to_regclass('public.nca_epg_auto_match_channels') is null then
    create table public.nca_epg_auto_match_channels (
      match_id uuid not null references public.matches(id) on delete cascade,
      channel_id uuid not null references public.channels(id) on delete cascade,
      programme_title text not null,
      programme_start timestamptz not null,
      guide_updated_at timestamptz not null default now(),
      last_verified_at timestamptz not null default now(),
      primary key (match_id, channel_id)
    );
    alter table public.nca_epg_auto_match_channels enable row level security;
    revoke all on public.nca_epg_auto_match_channels from public, anon, authenticated;
    grant select on public.nca_epg_auto_match_channels to authenticated;
    grant select, insert, update, delete on public.nca_epg_auto_match_channels to service_role;
    create policy "Authenticated NCA admins may inspect verified TV guide assignme"
      on public.nca_epg_auto_match_channels for select to authenticated
      using ((select public.is_admin()));
  end if;
end $$;
