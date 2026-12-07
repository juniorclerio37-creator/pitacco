import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const read=p=>readFileSync(new URL(p,import.meta.url),'utf8');
test('Play is a separate API 36 project sharing the real courier implementation',()=>{
 const play=read('./android-play/app/build.gradle');
 const direct=read('./android-app/app/build.gradle');
 assert.match(play,/applicationId 'br\.com\.pitacco\.entregador'/);
 assert.match(play,/targetSdk 36/);
 assert.match(play,/versionCode 43/);
 assert.match(play,/java\.exclude '\*\*\/CourierAppUpdater\.java'/);
 assert.match(direct,/versionCode 42/);
 assert.equal(play.match(/versionName '([^']+)'/)[1],direct.match(/versionName '([^']+)'/)[1]);
 assert.match(direct,/targetSdk 35/);
});
test('Play edition removes installer permission and provider and does not download or install packages',()=>{
 const manifest=read('./android-play/app/src/release/AndroidManifest.xml');
 assert.match(manifest,/REQUEST_INSTALL_PACKAGES" tools:node="remove"/);
 assert.match(manifest,/\.updater" tools:node="remove"/);
 const stub=read('./android-play/app/src/main/java/br/com/pitacco/entregador/PlayCourierVersion.java');
 assert.match(stub,/return "play:"/);
 assert.doesNotMatch(stub,/startActivity|ACTION_INSTALL_PACKAGE|HttpURLConnection|FileProvider|DownloadManager/);
 assert.match(read('./android-app/app/src/main/AndroidManifest.xml'),/REQUEST_INSTALL_PACKAGES/);
});
test('shared UI never checks external APK or installs one after receiving Play channel marker',()=>{
 const ui=read('./app-update-ui.mjs');
 assert.match(ui,/data\.startsWith\('version:play:'\)/);
 assert.match(ui,/if\(state\.checking\|\|state\.play\)return;/);
 assert.match(ui,/if\(state\.play\|\|!native\|\|!state\.latest\)return;/);
 assert.match(ui,/action\.hidden=true;hint\.hidden=true;check\.hidden=true;/);
});

test('official AAB signing is explicit, main-only and separate from distribution key',()=>{
 const workflow=read('../.github/workflows/courier-google-play.yml');
 assert.ok(workflow.includes("github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/main'"));
 assert.match(workflow,/PITACCO_PLAY_UPLOAD_KEYSTORE_BASE64/);
 assert.doesNotMatch(workflow,/PITACCO_ANDROID_KEYSTORE_BASE64/);
 assert.match(read('./android-play/sign-aab.sh'),/Upload certificate mismatch/);
 assert.match(workflow,/PITACCO_FIREBASE_ANDROID_JSON/);
});

import {verifyApproval} from './android-play/approval-gate.mjs';
test('official bundle requires explicit approval of an already published exact APK',()=>{
 const revision='a'.repeat(40),digest='b'.repeat(64),version='2.0.22';
 const approval={approved:true,revision,version,apk_sha256:digest,approved_at:'2026-12-08T13:00:00Z',approval_reference:'owner approval'};
 const release={draft:false,prerelease:false,tag_name:'pitacco-entregador-v'+version+'-'+revision.slice(0,12),published_at:'2026-12-08T12:00:00Z',assets:[{name:'Pitacco-Entregador-'+version+'.apk',digest:'sha256:'+digest,state:'uploaded',size:2000000},{name:'ASSINATURA-ANDROID.txt',state:'uploaded'},{name:'SHA256-ANDROID.txt',state:'uploaded'}]};
 assert.equal(verifyApproval(approval,release,revision).sha256,digest);
 assert.throws(()=>verifyApproval({...approval,approved:false},release,revision));
 assert.throws(()=>verifyApproval(approval,release,'c'.repeat(40)));
 assert.throws(()=>verifyApproval({...approval,apk_sha256:'c'.repeat(64)},release,revision));
 assert.throws(()=>verifyApproval(approval,{...release,prerelease:true},revision));
 assert.throws(()=>verifyApproval({...approval,approved_at:'2026-12-08T11:00:00Z'},release,revision));
 const recorded=JSON.parse(read('./android-play/release-approval.json'));
 assert.equal(typeof recorded.approved,'boolean');
 if(recorded.approved){
  assert.match(recorded.revision,/^[0-9a-f]{40}$/);
  assert.match(recorded.apk_sha256,/^[0-9a-f]{64}$/);
  assert.match(recorded.version,/^\d+\.\d+\.\d+$/);
  assert.ok(Number.isFinite(Date.parse(recorded.approved_at)));
  assert.ok(recorded.approval_reference.trim());
 }else assert.equal(recorded.revision,null);
 const workflow=read('../.github/workflows/courier-google-play.yml');
 assert.match(workflow,/git checkout --detach "\$APPROVED_REVISION"/);
 assert.ok(workflow.indexOf('approval-gate.mjs')<workflow.indexOf('Build bundle with official Firebase registration'));
});
