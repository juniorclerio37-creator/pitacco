import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const read=p=>readFileSync(new URL(p,import.meta.url),'utf8');
test('Play is a separate API 36 project sharing the real courier implementation',()=>{
 const play=read('./android-play/app/build.gradle');
 const direct=read('./android-app/app/build.gradle');
 assert.match(play,/applicationId 'br\.com\.pitacco\.entregador'/);
 assert.match(play,/targetSdk 36/);
 assert.match(play,/versionCode 42/);
 assert.match(play,/java\.exclude '\*\*\/CourierAppUpdater\.java'/);
 assert.match(direct,/versionCode 41/);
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
