-- Follow-up to 20261223150000: keep_channel_station_name() lets
-- epg_display_name override name, so the raw beIN station ids and
-- double-space Sao Paulo names must be fixed in epg_display_name.
update public.channels
   set epg_display_name = 'beIN Sports English 1'
 where epg_display_name = 'beIN_SPORTS1_ENGLISH_Digital_Mono_EN'
   and epg_id = 'beIN_SPORTS1_ENGLISH_Digital_Mono_EN.bein';
update public.channels
   set epg_display_name = 'beIN Sports English 2'
 where epg_display_name = 'beIN_SPORTS2_ENGLISH_Digital_Mono_EN'
   and epg_id = 'beIN_SPORTS2_ENGLISH_Digital_Mono_EN.bein';
update public.channels
   set epg_display_name = regexp_replace(epg_display_name, '\s+', ' ', 'g')
 where epg_display_name like 'São Paulo/SP  %';
