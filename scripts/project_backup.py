#!/usr/bin/env python3
"""Create a reproducible source recovery ZIP, never database rows or secret files.

T10 owner decision (2026-12-21): the source backup is PRIVATE. It is
delivered only through the allowlisted Admin bot from authenticated
storage (see telegram_project_backup.mjs); the public feed copy is a
legacy fallback that must be removed once private storage is seeded
(docs/AUDIT2_OWNER_DECISIONS.md). Regardless of where it is published,
creation fails closed on a secret scan: deny-listed filenames are
excluded and every included file is scanned for high-confidence secret
patterns (gitleaks-style). A hit blocks the backup; it is never
silently included or redacted.
"""
import argparse,datetime,hashlib,json,re,subprocess,zipfile,shutil
from pathlib import Path

# Filenames that must never enter the archive, even if tracked.
DENY=re.compile(
 r'(^|/)(\.env(?:\.[^/]*)?|key\.properties|local\.properties'
 r'|credentials[^/]*|service[-_.]?account[^/]*|google-services\.json|GoogleService-Info\.plist'
 r'|id_rsa[^/]*|id_ed25519[^/]*|[^/]*\.token)(/|$)'
 r'|\.(jks|keystore|p12|pfx|pem|key|p8)$',re.I)

# High-confidence secret patterns scanned in every included file.
# Publishable client keys (sb_publishable_...) are public by design and
# deliberately not matched. Firebase web API keys (AIza...) are public
# client identifiers restricted by Firebase rules; they are allowed
# only in the one known client-config file below.
SECRET_PATTERNS=[
 ('private-key',re.compile(rb'-----BEGIN (?:RSA |EC |OPENSSH |ENCRYPTED )?PRIVATE KEY-----')),
 ('aws-access-key',re.compile(rb'\bAKIA[0-9A-Z]{16}\b')),
 ('github-token',re.compile(rb'\bgh[pousr]_[A-Za-z0-9]{36,}\b|\bgithub_pat_[A-Za-z0-9_]{20,}\b')),
 ('telegram-bot-token',re.compile(rb'\b\d{8,10}:[A-Za-z0-9_-]{35}\b')),
 ('supabase-secret-key',re.compile(rb'\bsb_secret_[A-Za-z0-9_-]+')),
 ('slack-token',re.compile(rb'\bxox[baprs]-[A-Za-z0-9-]{10,}\b')),
 ('google-api-key',re.compile(rb'\bAIza[0-9A-Za-z_-]{35}\b')),
 ('jwt',re.compile(rb'\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b')),
]
SECRET_ALLOWLIST={
 # path -> pattern names allowed in that file (public client config).
 'admin_app/lib/services/admin_identity.dart':{'google-api-key'},
}

def scan_for_secrets(name,data):
 """Raise ValueError if data contains a high-confidence secret."""
 allowed=SECRET_ALLOWLIST.get(name,set())
 for label,pattern in SECRET_PATTERNS:
  if label in allowed:continue
  if pattern.search(data):
   raise ValueError(f'Secret scan blocked backup: {label} pattern in {name}')

def create(root,output):
 root=Path(root).resolve();out=Path(output).resolve();out.mkdir(parents=True,exist_ok=True)
 sha=subprocess.check_output(['git','rev-parse','HEAD'],cwd=root,text=True).strip()
 paths=subprocess.check_output(['git','ls-files','-z'],cwd=root).decode().split('\0')
 files={}
 for name in sorted(filter(None,paths)):
  if DENY.search(name) or name.startswith(('public/releases/','customer_profiles/private/')):continue
  path=root/name
  if path.is_symlink():raise ValueError('Refusing symlink: '+name)
  data=path.read_bytes()
  scan_for_secrets(name,data)
  files[name]=data
 files['RESTORE-README.txt']=(f'Source snapshot: {sha}\nVerify files using BACKUP-INVENTORY.json.\nRestore Git repository, install pinned dependencies, provision the backend and apply migrations in filename order to a NEW empty database. Never replay historical migrations on production.\nSigning keys, provider tokens, GitHub/Supabase/Cloudflare secrets, google-services.json and database DATA are not in this archive. Store those separately in an encrypted recovery vault. Do not generate a new signing key when updating an installed app.\nAPK files: use private Admin bot /apk_admin and /apk_viewer.\nThis archive is private owner material: do not publish it on a public feed or repository branch.\n').encode()
 inventory={'source_commit':sha,'files':{k:hashlib.sha256(v).hexdigest() for k,v in files.items()},'scope':'source-and-recovery-instructions','excluded':['database rows and user data','environment secrets','signing keystores','private customer profiles','google-services.json','APK binaries (available through /apk)']}
 files['BACKUP-INVENTORY.json']=json.dumps(inventory,indent=2).encode()
 # T3-30: versioned object name; manifest is the atomic pointer
 # published last, so readers never see a half-updated pair.
 target=out/f'NCA-project-source-{sha[:12]}.zip'
 with zipfile.ZipFile(target,'w',compression=zipfile.ZIP_DEFLATED,compresslevel=9) as archive:
  for name,data in sorted(files.items()):
   info=zipfile.ZipInfo(name,date_time=(2020,1,1,0,0,0));info.compress_type=zipfile.ZIP_DEFLATED;info.external_attr=0o100644<<16;archive.writestr(info,data)
 payload=target.read_bytes()
 if not 0<len(payload)<=45*1024*1024:raise ValueError('Source archive exceeds bot delivery limit')
 shutil.copyfile(target,out/'NCA-project-source.zip')  # local verify alias
 manifest={'source_commit':sha,'filename':target.name,'size_bytes':len(payload),'sha256':hashlib.sha256(payload).hexdigest(),'scope':inventory['scope'],'generated_at':datetime.datetime.now(datetime.timezone.utc).isoformat()}
 (out/'source-latest.json').write_text(json.dumps(manifest,indent=2)+'\n');return manifest
if __name__=='__main__':
 p=argparse.ArgumentParser();p.add_argument('--output',required=True);a=p.parse_args();print(json.dumps(create(Path(__file__).resolve().parents[1],a.output)))
