-- V3-28: fetch one highlight (with lines) by id so restored metadata
-- rows beyond the first search page can still refetch their lines.
-- Additive only; old APKs are unaffected.
create function public.viewer_highlight_by_id(p_id text)
returns setof jsonb language sql stable security invoker set search_path = '' as $$
  select to_jsonb(m) || jsonb_build_object(
    'title', m.home_team || ' vs ' || m.away_team,
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', h.id, 'title', h.title, 'stream_url', h.video_url,
        'stream_type', h.stream_type, 'referer', h.referer,
        'origin', h.origin, 'user_agent', h.user_agent
      ) order by h.sort_order, h.id)
      from public.highlights h where h.match_id = m.id and h.is_active
    ), '[]'::jsonb)
  )
  from public.highlight_matches m
  where m.id::text = p_id
  union all
  select jsonb_build_object(
    'id', h.id, 'title', h.title, 'thumbnail_url', h.thumbnail_url,
    'lines', jsonb_build_array(jsonb_build_object(
      'id', h.id, 'title', h.title, 'stream_url', h.video_url,
      'stream_type', h.stream_type, 'referer', h.referer,
      'origin', h.origin, 'user_agent', h.user_agent
    ))
  )
  from public.highlights h
  where h.match_id is null and h.is_active and h.id::text = p_id
  limit 1
$$;
revoke all on function public.viewer_highlight_by_id(text) from public;
grant execute on function public.viewer_highlight_by_id(text) to anon, authenticated;
