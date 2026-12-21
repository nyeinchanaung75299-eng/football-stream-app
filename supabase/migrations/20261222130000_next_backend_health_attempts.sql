-- Next backend batch: channel-health poison-item caps.
--
-- Reliability gap: a health item whose finish always failed (or whose
-- line config kept changing mid-probe) reset to 'pending' forever.
-- The job never completed, the 2-minute recovery cron kept re-kicking
-- the worker, and the same line was re-probed indefinitely. Attempts
-- were already counted on claim but never capped.
--
-- Fix: after 5 attempts an item is finished as 'unknown' (never as a
-- fabricated healthy/failed result) both on the config-changed path in
-- finish_channel_health_item and on the expired-lease path in
-- claim_channel_health_items. A cancelled/paused job is also no longer
-- flipped to 'completed' by a late finish.
-- Signatures and grants are unchanged; service_role only.

create or replace function public.claim_channel_health_items(p_limit integer default 24)
returns table(item_id bigint,line_id uuid,config_hash text,configuration jsonb)
language plpgsql security invoker set search_path='' as $$
begin
 -- Exhausted items (worker died / finish kept failing) finish as
 -- unknown instead of being re-claimed forever.
 with exhausted as (
  update public.channel_health_job_items i
   set status='done', lease_until=null,
       result=jsonb_build_object(
         'health_status','unknown','http_status',0,'latency_ms',0,
         'manifest_status','unavailable','segment_status','not_tested',
         'drm_status','unknown',
         'detail','Health check attempts exhausted')
   from public.channel_health_jobs j
   where j.id=i.job_id and j.status='running'
     and i.status='checking' and i.lease_until<now()
     and i.attempts>=5
   returning i.job_id
 )
 update public.channel_health_jobs j
    set updated_at=now(), status='completed'
   where j.status='running'
     and j.id in (select job_id from exhausted)
     and not exists (select 1 from public.channel_health_job_items i
                      where i.job_id=j.id and i.status<>'done');
 return query with claimed as (
  select i.id from public.channel_health_job_items i join public.channel_health_jobs j on j.id=i.job_id
  where j.status='running' and (i.status='pending' or i.status='checking' and i.lease_until<now())
  order by i.id for update of i skip locked limit least(greatest(p_limit,1),32)
 ), changed as (
  update public.channel_health_job_items i set status='checking',lease_until=now()+interval '2 minutes',attempts=attempts+1
  from claimed c where i.id=c.id returning i.*
 ) select i.id,i.line_id,i.config_hash,case when l.id is null then null else jsonb_build_object(
  'stream_url',l.stream_url,'stream_type',l.stream_type,'referer',l.referer,'origin',l.origin,'key_id',l.key_id,'key_data',l.key_data) end
 from changed i left join public.channel_lines l on l.id=i.line_id;
end $$;

create or replace function public.finish_channel_health_item(p_item bigint,p_hash text,p_result jsonb) returns boolean
language plpgsql security invoker set search_path='' as $$
declare item public.channel_health_job_items;
begin
 select * into item from public.channel_health_job_items where id=p_item for update;
 if not found or item.status<>'checking' or item.config_hash is distinct from p_hash then return false; end if;
 if item.line_id is not null and public.channel_line_config_hash(item.line_id) is distinct from p_hash then
  if item.attempts>=5 then
   -- Config changed on every attempt: finish unknown rather than
   -- re-queueing forever. The next scheduled scan picks up the
   -- current config as a fresh item.
   update public.channel_health_job_items
      set status='done',lease_until=null,
          result=jsonb_build_object(
            'health_status','unknown','http_status',0,'latency_ms',0,
            'manifest_status','unavailable','segment_status','not_tested',
            'drm_status','unknown',
            'detail','Source kept changing during health checks')
    where id=p_item;
  else
   update public.channel_health_job_items set status='pending',config_hash=public.channel_line_config_hash(item.line_id),lease_until=null where id=p_item;
   return false;
  end if;
 else
  update public.channel_lines set health_status=p_result->>'health_status',health_http_status=(p_result->>'http_status')::integer,
   health_latency_ms=(p_result->>'latency_ms')::integer,last_checked_at=now(),
   manifest_status=p_result->>'manifest_status',segment_status=p_result->>'segment_status',drm_status=p_result->>'drm_status',
   health_detail=left(p_result->>'detail',180),configuration_status=case
    when p_result->>'drm_status'='missing_configuration' then 'requires_drm'
    when p_result->>'drm_status'='configured' then 'configured'
    when p_result->>'drm_status'='not_required' then 'clear' else configuration_status end
   where id=item.line_id;
  update public.channel_health_job_items set status='done',lease_until=null,result=p_result where id=p_item;
 end if;
 -- Only a running job completes; a late finish must not resurrect a
 -- cancelled/paused job into 'completed'.
 update public.channel_health_jobs set updated_at=now(),status=case when not exists(
  select from public.channel_health_job_items where job_id=item.job_id and status<>'done') then 'completed' else status end
  where id=item.job_id and status='running';
 return true;
end $$;

revoke all on function public.claim_channel_health_items(integer),
 public.finish_channel_health_item(bigint,text,jsonb) from public,anon,authenticated;
grant execute on function public.claim_channel_health_items(integer),
 public.finish_channel_health_item(bigint,text,jsonb) to service_role;

notify pgrst,'reload schema';
