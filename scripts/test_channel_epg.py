import importlib.util
import gzip
import pathlib
import tempfile
import unittest
from unittest.mock import patch
from datetime import datetime, timezone

spec=importlib.util.spec_from_file_location('channel_epg',pathlib.Path(__file__).with_name('channel_epg.py'))
epg=importlib.util.module_from_spec(spec);spec.loader.exec_module(epg)

class ChannelEpgTests(unittest.TestCase):
    def test_xml_budgets_reject_oversized_feeds_and_programme_lists(self):
        with tempfile.TemporaryDirectory() as folder:
            cache = pathlib.Path(folder)
            with gzip.open(cache / 'fixture.xml.gz', 'wb') as output:
                output.write(b'<tv><programme/><programme/></tv>')
            args = ('fixture', 'https://example.invalid/guide.xml.gz', 'QA'), cache, datetime(2026,11,8,6,tzinfo=timezone.utc)
            with patch.object(epg, 'MAX_XML_BYTES', 16):
                with self.assertRaisesRegex(ValueError, 'decompressed size budget'):
                    epg.read_feed(*args)
            with patch.object(epg, 'MAX_XML_PROGRAMMES', 1):
                with self.assertRaisesRegex(ValueError, 'programme count budget'):
                    epg.read_feed(*args)

    def test_timezone_and_invalid_wall_time(self):
        self.assertEqual(epg.timestamp('20261108103000 +0530'),epg.timestamp('20261108050000 +0000'))
        self.assertIsNone(epg.timestamp('20260230123000 +0000'))
        self.assertIsNone(epg.timestamp('20261108123000'))

    def test_ambiguous_country_numeric_slots_and_unverified_regions_stay_unbound(self):
        row={'id':'Fox.es','country':'ES','station':'fox','feed':'test','programmes':[{'start':1}]}
        self.assertIsNone(epg.propose_binding({'name':'FOX (NITRO)'},{'fox':[row]}, {}, {})[0])
        self.assertIsNone(epg.propose_binding({'name':'16'}, {'16':[row]}, {}, {})[0])
        self.assertIsNone(epg.propose_binding({'name':'beIN SPORTS Region unverified'}, {}, {}, {})[0])
        self.assertIsNone(epg.propose_binding({'name':'Unknown Sports'}, {'unknownsports':[row]}, {}, {})[0])
        self.assertIsNone(epg.propose_binding({'name':'Sky Sports 1 - AQ'}, {'skysports1':[row]}, {}, {('skysports1','GB'):{'Sky1.gb'}})[0])

    def test_exact_station_and_explicit_region_match_preserves_language_and_variant(self):
        row={'id':'Sports1.au','country':'AU','station':'sports1','feed':'test','programmes':[{'start':1}]}
        index={'sports1':[row]}
        selected,_=epg.propose_binding({'name':'Sports 1 Australia'},index,{}, {})
        self.assertEqual(selected,row)
        self.assertIsNone(epg.propose_binding({'name':'Sports 1 UK'},index,{}, {})[0])
        self.assertNotEqual(epg.station_name('Star Sports 1 Hindi HD'),epg.station_name('Star Sports 1 HD'))
        self.assertNotEqual(epg.station_name('Sky Sports Premier League'),epg.station_name('Sky Sports Football'))
        self.assertNotEqual(epg.station_name('Fox Sports 4K'),epg.station_name('Fox Sports'))
        self.assertNotEqual(epg.station_name('Sky Sport UHD'),epg.station_name('Sky Sport'))
        self.assertEqual(epg.station_name('01:00 WIB Home vs Away Football TNT Sports 3 - AQ'),'tntsports3')
        self.assertEqual(epg.country_hint({'name':'01:00 WIB France vs Portugal Football Tennis Channel - AQ'}),'')
        self.assertEqual(epg.country_hint({'name':'01:00 WIB France vs Portugal Football Tennis Channel USA'}),'US')
        self.assertEqual(epg.country_hint({'name':'Sky Sport F1 DE - AQ'}),'DE')
        self.assertEqual(epg.country_hint({'name':'Zee Cinema','category':'India'}),'IN')
        self.assertEqual(epg.station_name('CBS GOLAZO AQ'),'cbssportsgolazonetwork')
        self.assertEqual(epg.station_name('Eleven Sports 3 Poland'),'elevensports3')
        self.assertEqual(epg.station_name('beIN ENGLISH 1'),epg.station_name('beIN Sports English 1'))
        self.assertNotEqual(epg.station_name('beIN ENGLISH'),epg.station_name('beIN Sports English 1'))

    def test_stale_or_placeholder_programmes_do_not_create_a_fresh_binding(self):
        with tempfile.TemporaryDirectory() as folder:
            path=pathlib.Path(folder)/'fixture.xml'
            path.write_text('''<tv><channel id="Sports1.au"><display-name>Sports 1</display-name></channel>
              <programme channel="Sports1.au" start="20251001000000 +0000" stop="20251001020000 +0000"><title>Home vs Away</title></programme>
              <programme channel="Sports1.au" start="20261108000000 +0000" stop="20261108120000 +0000"><title>Off Air</title></programme></tv>''')
            rows=epg.read_feed(('fixture','https://example.invalid/fixture.xml','AU'),pathlib.Path(folder),datetime(2026,11,8,5,tzinfo=timezone.utc))
            self.assertEqual(rows,[])

    def test_historical_different_station_names_are_not_automatic_aliases(self):
        data=b'id,name,alt_names,country,closed,replaced_by\nSonyTen3.in,Sony Sports Ten 3,Ten Cricket,IN,,\n'
        _,aliases=epg.official_directory(data)
        self.assertNotIn(('tencricket','IN'),aliases)

    def test_saved_station_bindings_keep_their_original_source_and_exact_id(self):
        self.assertEqual(epg.saved_feed('US2'),'share_US2')
        self.assertEqual(epg.saved_feed('GH:share_US2'),'share_US2')
        self.assertEqual(epg.saved_feed('UK1'),'share_UK1')
        self.assertEqual(epg.saved_feed('AU1'),'share_AU1')
        self.assertEqual(epg.saved_feed('MX1'),'share_MX1')
        # Bare epgshare codes publish too; CA1 is the legacy CA2 label.
        self.assertEqual(epg.saved_feed('DE1'),'share_DE1')
        self.assertEqual(epg.saved_feed('CA2'),'share_CA2')
        self.assertEqual(epg.saved_feed('CA1'),'share_CA2')
        self.assertEqual(epg.saved_feed('UY1'),'share_UY1')
        self.assertIsNone(epg.saved_feed('unknown'))
        self.assertIsNone(epg.saved_feed('IC_CA'))
        # Largest saved feeds (US2/FreeTV/CA2) exceed the old 64MB cap.
        self.assertGreater(epg.MAX_XML_BYTES, 81*1024*1024)

    def test_uk_directory_and_feed_suffix_match_gb_hints_without_changing_ids(self):
        official,aliases=epg.official_directory(b'id,name,alt_names,country,closed,replaced_by\nMUTV.uk,MUTV,,UK,,\n')
        feed={'id':'MUTV.uk','names':['MUTV UK'],'country':'GB',
              'feed':'share_UK1','programmes':[{'start':1}]}
        index=epg.candidate_index([feed],official,aliases)
        selected,_=epg.propose_binding({'name':'MUTV UK'},index,official,aliases)
        self.assertEqual(selected['id'],'MUTV.uk')
        self.assertEqual(selected['country'],'GB')
        self.assertIsNone(epg.propose_binding({'name':'MUTV Australia'},index,official,aliases)[0])

    def test_bein_english_service_uses_only_the_numbered_published_english_station(self):
        with tempfile.TemporaryDirectory() as folder:
            data='<tv>'
            for service in ('1_ENGLISH_Digital_Mono_EN','1_ENGLISH_Digital_Mono_AR','1_DIGITAL_Mono_EN'):
                identity='beIN_SPORTS'+service+'.bein'
                data+=f'<channel id="{identity}"><display-name>{identity[:-5]}</display-name></channel>'
                data+=f'<programme channel="{identity}" start="20261108050000 +0000" stop="20261108080000 +0000"><title>Live football</title></programme>'
            data+='</tv>'
            with gzip.open(pathlib.Path(folder)/'share_BEIN1.xml.gz','wb') as output:output.write(data.encode())
            rows=epg.read_feed(('share_BEIN1','https://example.invalid/guide.xml.gz','QA'),pathlib.Path(folder),datetime(2026,11,8,6,tzinfo=timezone.utc))
            official,aliases=epg.official_directory(b'id,name,alt_names,country,closed,replaced_by\nbeINSportsEnglish1.qa,beIN Sports English 1,,QA,,\n')
            index=epg.candidate_index(rows,official,aliases)
            selected,_=epg.propose_binding({'name':'beIN ENGLISH 1'},index,official,aliases)
            self.assertEqual(selected['id'],'beIN_SPORTS1_ENGLISH_Digital_Mono_EN.bein')
            self.assertEqual(selected['names'][0],'beIN_SPORTS1_ENGLISH_Digital_Mono_EN')
            self.assertIsNone(epg.propose_binding({'name':'beIN ENGLISH'},index,official,aliases)[0])

    def test_budgets_host_allowlist_and_atomic_output(self):
        self.assertLessEqual(epg.MAX_XML_BYTES, 96*1024*1024)
        self.assertLessEqual(epg.EPG_FEED_WORKERS, 2)
        for bad in ('http://raw.githubusercontent.com/x.xml',
                    'https://example.invalid/guide.xml',
                    'https://raw.githubusercontent.com.evil.invalid/x.xml'):
            with self.assertRaisesRegex(ValueError, 'not allowlisted'):
                epg.read_url(bad)
        with tempfile.TemporaryDirectory() as folder:
            out = pathlib.Path(folder)/'channel-epg.json'
            out.write_text('previous')
            epg.write_atomic(out, '{"ok":true}')
            self.assertEqual(out.read_text(), '{"ok":true}')
            self.assertEqual([p.name for p in pathlib.Path(folder).iterdir()],
                             ['channel-epg.json'])

    def test_retained_programmes_are_stream_filtered_per_channel(self):
        with tempfile.TemporaryDirectory() as folder:
            programmes = ''.join(
                f'<programme channel="Sports1.au" start="20261108{hour:02d}0000 +0000" '
                f'stop="20261108{hour:02d}3000 +0000"><title>Show {hour}</title></programme>'
                for hour in range(6, 24))
            data = ('<tv><channel id="Sports1.au"><display-name>Sports 1</display-name>'
                    '</channel>' + programmes + '</tv>')
            path = pathlib.Path(folder)/'fixture.xml'
            path.write_text(data)
            with patch.object(epg, 'MAX_RETAINED_PER_CHANNEL', 4):
                rows = epg.read_feed(
                    ('fixture', 'https://raw.githubusercontent.com/fixture.xml', 'AU'),
                    pathlib.Path(folder),
                    datetime(2026, 11, 8, 5, tzinfo=timezone.utc))
            self.assertEqual(len(rows), 1)
            titles = [p['title'] for p in rows[0]['programmes']]
            self.assertLessEqual(len(titles), 4)
            self.assertEqual(titles[0], 'Show 6')

    def test_slovak_sport1_empty_feed_falls_back_to_shared_czech_schedule(self):
        # Sport1.HD.sk publishes no programmes in the Slovak file while
        # the shared CZ/SK schedule twin Sport1.cz does; the Slovak
        # binding must keep its identity instead of losing the guide.
        twin={'id':'Sport1.cz','feed':'share_CZ1','country':'CZ',
              'names':['Sport1'],'programmes':[{'start':1,'end':2,'title':'Fotbal'}]}
        by_id={('share_CZ1','Sport1.cz'):twin}
        self.assertEqual(
            epg.simulcast_fallback('share_SK1','Sport1.HD.sk',by_id),twin)
        self.assertEqual(
            epg.simulcast_fallback('share_SK1','Nova.Sport.1.HD.sk',
                                   {('share_CZ1','Nova.Sport.1.cz'):twin}),twin)
        self.assertIsNone(epg.simulcast_fallback('share_SK1','Sport1.HD.sk',{}))
        self.assertIsNone(epg.simulcast_fallback('share_CZ1','Sport1.cz',by_id))
        empty={('share_CZ1','Sport1.cz'):{**twin,'programmes':[]}}
        self.assertIsNone(epg.simulcast_fallback('share_SK1','Sport1.HD.sk',empty))

if __name__=='__main__':unittest.main()
