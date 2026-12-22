-- Sport1/Sport2/Nova Sport streams come from a Slovak provider
-- (dash2.antik.sk), so their EPG bindings must be the Slovak
-- stations, not the Czech ones. Sport2 HD was already Slovak;
-- Sport1 and Nova Sport 1/2 were bound to CZ1. The Slovak
-- epgshare file publishes Sport1.HD.sk with no programmes, so
-- scripts/channel_epg.py falls back to the shared CZ/SK schedule
-- twin while keeping this Slovak identity.
update public.channels
   set epg_id = 'Sport1.HD.sk', epg_source = 'SK1'
 where id = '99a790b5-a3e8-5254-ac37-3a5944633d87'
   and epg_id = 'Sport1.cz' and epg_source = 'CZ1';

update public.channels
   set epg_id = 'Nova.Sport.1.HD.sk', epg_source = 'SK1'
 where id = 'f27f95e3-8fc6-5c6a-864d-47f826318abe'
   and epg_id = 'Nova.Sport.1.cz' and epg_source = 'CZ1';

update public.channels
   set epg_id = 'Nova.Sport.2.HD.sk', epg_source = 'SK1'
 where id = '8a1deb12-2b84-5878-ad06-f47971606e7b'
   and epg_id = 'Nova.Sport.2.cz' and epg_source = 'CZ1';
