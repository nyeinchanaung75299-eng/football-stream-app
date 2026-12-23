import json,tempfile,unittest
from pathlib import Path
from customer_profile import ROOT,load_profile,prepare,scan_binary
class ProfileTests(unittest.TestCase):
 def test_two_customers_export_without_production_fallback(self):
  with tempfile.TemporaryDirectory() as tmp:
   for name in ('a','b'):
    report=prepare(ROOT/f'customer_profiles/demo-{name}.json',Path(tmp)/name)
    self.assertFalse(report['commercial_release_approved'])
    for app in ('admin_app','user_app'):
     text=(Path(tmp)/name/app/'lib/main.dart').read_text()
     self.assertNotIn('woggzixprvyjnfjzsglz',text)
     # A-28: the publishable key lives in network_endpoints.dart.
     endpoints=(Path(tmp)/name/app/'lib/network_endpoints.dart').read_text()
     self.assertNotIn('woggzixprvyjnfjzsglz',endpoints)
     # Shared literals moved to nca_shared (#39); key must be transformed there.
     shared=(Path(tmp)/name/'packages/nca_shared/lib/network_endpoints.dart').read_text()
     self.assertNotIn('woggzixprvyjnfjzsglz',shared)
     self.assertIn(f'sb_publishable_placeholder_{name}',shared)
    home=(Path(tmp)/name/'user_app/lib/telegram_links.dart').read_text()
    self.assertNotIn('NyeinCHANAUNG7',home);self.assertIn(f'Demo{name.upper()}TVSupport',home)
    identity=(Path(tmp)/name/'admin_app/lib/services/admin_identity.dart').read_text()
    self.assertNotIn('nca-admin',identity);self.assertNotIn('218156804573',identity)
    self.assertIn('CUSTOMER_FIREBASE_WEB_API_KEY',identity)
    self.assertFalse((Path(tmp)/name/'.github').exists())
    # nca_shared is a path dependency of both apps; the export must carry it
    # or flutter create/pub get fails in the customer tree.
    self.assertTrue((Path(tmp)/name/'packages/nca_shared/pubspec.yaml').is_file())
    # B2-40: Cloudflare/Vercel backend templates ship transformed.
    self.assertEqual(report['backend_templates'],['cloudflare/','vercel/','supabase/'])
    for template in ('cloudflare/public-api/src/index.js',
                     'cloudflare/network-backup/_worker.js',
                     'vercel/network-backup/api/proxy.js'):
     text=(Path(tmp)/name/template).read_text()
     self.assertNotIn('nyeinchanaung',text);self.assertNotIn('woggzixprvyjnfjzsglz',text)
    wrangler=(Path(tmp)/name/'cloudflare/public-api/wrangler.toml').read_text()
    self.assertIn('REPLACE_WITH_CUSTOMER_BINDING_ID',wrangler)
    self.assertFalse((Path(tmp)/name/'user_app/assets/nca_icon.webp').exists())
    for app in ('admin_app','user_app'):
     pubspec=(Path(tmp)/name/app/'pubspec.yaml').read_text()
     if 'assets/customer_icon.png' in pubspec:
      self.assertTrue((Path(tmp)/name/app/'assets/customer_icon.png').is_file(),f'{app} pubspec asset missing from export')
    with self.assertRaises(ValueError):prepare(ROOT/f'customer_profiles/demo-{name}.json',Path(tmp)/name)
   self.assertNotEqual((Path(tmp)/'a/user_app/lib/main.dart').read_text(),(Path(tmp)/'b/user_app/lib/main.dart').read_text())
   for name,color in (('a','2878D0'),('b','C04080')):
    theme=(Path(tmp)/name/'user_app/lib/app_theme.dart').read_text()
    self.assertIn('Color(0xFF'+color+')',theme)
    for original in ('0xFF22D67B','0xFF0F9D58','0xFF35E58D','0xFF27C77D','0xFF19BFA2','0xFF0B6B45','0xFF2EE59D'):
     self.assertNotIn('Color('+original+')',theme)
 def test_production_alias_and_unknown_field_rejected(self):
  p=json.loads((ROOT/'customer_profiles/demo-a.json').read_text())
  with tempfile.TemporaryDirectory() as tmp:
   path=Path(tmp)/'profile.json';p['supabase_ref']='woggzixprvyjnfjzsglz';path.write_text(json.dumps(p))
   with self.assertRaises(ValueError):load_profile(path)
   p['supabase_ref']='aaaaaaaaaaaaaaaaaaaa';p['service_role_key']='must-not-export';path.write_text(json.dumps(p))
   with self.assertRaises(ValueError):load_profile(path)
   del p['service_role_key'];p['telegram_handle']='NyeinCHANAUNG7';path.write_text(json.dumps(p))
   with self.assertRaises(ValueError):load_profile(path)
 def test_logo_path_cannot_escape_export_or_overwrite_checkout(self):
  p=json.loads((ROOT/'customer_profiles/demo-a.json').read_text())
  with tempfile.TemporaryDirectory() as tmp:
   profile=Path(tmp)/'profile.json'
   for logo in [str(ROOT/'customer_profiles/assets/demo-a.png'),'customer_profiles/../customer_profiles/assets/demo-a.png']:
    p['logo_png']=logo;profile.write_text(json.dumps(p))
    with self.assertRaises(ValueError):
     load_profile(profile)
 def test_binary_scan_rejects_production_markers_and_unknown_types(self):
  with self.assertRaises(ValueError):
    scan_binary('icon.png',b'\x89PNG woggzixprvyjnfjzsglz')
  with self.assertRaises(ValueError):
    scan_binary('payload.bin',b'\x00\x01')
  scan_binary('icon.png',b'\x89PNG clean')
if __name__=='__main__':
 unittest.main()
