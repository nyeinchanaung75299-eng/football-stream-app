-- Viewer-32: server-side highlights search/filter so results are complete
-- across all pages, not only the pages already loaded on the device.
-- Additive only: viewer_highlight_matches(integer) is unchanged, so old
-- APKs keep working; new clients fall back to it until this is deployed.
create function public.viewer_highlight_matches_search(
  p_offset integer default 0,
  p_query text default '',
  p_league text default null,
  p_today_only boolean default false
)
returns setof jsonb language sql stable security invoker set search_path = '' as $$
  select row_data from (
    select m.id, coalesce(m.kickoff_at, m.created_at) as match_time,
      to_jsonb(m) || jsonb_build_object(
        'title', m.home_team || ' vs ' || m.away_team,
        'lines', coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', h.id, 'title', h.title, 'stream_url', h.video_url,
            'stream_type', h.stream_type, 'referer', h.referer,
            'origin', h.origin, 'user_agent', h.user_agent
          ) order by h.sort_order, h.id)
          from public.highlights h where h.match_id = m.id and h.is_active
        ), '[]'::jsonb)
      ) as row_data
    from public.highlight_matches m
    where (nullif(btrim(coalesce(p_league, '')), '') is null
           or m.league = p_league)
      and (btrim(coalesce(p_query, '')) = ''
           or position(lower(btrim(p_query)) in lower(
                m.league || ' ' || m.home_team || ' ' || m.away_team)) > 0)
      and (not coalesce(p_today_only, false)
           or (m.kickoff_at at time zone 'Asia/Yangon')::date
              = (now() at time zone 'Asia/Yangon')::date)
    union all
    select h.id, h.created_at, jsonb_build_object(
      'id', h.id, 'title', h.title, 'thumbnail_url', h.thumbnail_url,
      'lines', jsonb_build_array(jsonb_build_object(
        'id', h.id, 'title', h.title, 'stream_url', h.video_url,
        'stream_type', h.stream_type, 'referer', h.referer,
        'origin', h.origin, 'user_agent', h.user_agent
      ))
    )
    from public.highlights h
    where h.match_id is null and h.is_active
      and (nullif(btrim(coalesce(p_league, '')), '') is null
           or p_league = 'Highlights')
      and (btrim(coalesce(p_query, '')) = ''
           or position(lower(btrim(p_query)) in lower(
                'Highlights ' || coalesce(h.title, ''))) > 0)
      and not coalesce(p_today_only, false)
  ) rows
  order by match_time desc, id
  offset greatest(coalesce(p_offset, 0), 0) limit 25
$$;
revoke all on function public.viewer_highlight_matches_search(integer, text, text, boolean) from public;
grant execute on function public.viewer_highlight_matches_search(integer, text, text, boolean) to anon, authenticated;
