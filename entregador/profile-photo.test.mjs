import test from "node:test";
import assert from "node:assert/strict";
import {readFileSync} from "node:fs";
import {photoPath,photoCrop,validatePhotoInput,MAX_PHOTO_BYTES,photoControls,photoObjectMissing} from "./profile-photo.mjs";
const uid="00000000-0000-4000-8000-000000000001";
test("photo uses a single authenticated account path",()=>{
 assert.equal(photoPath(uid),uid+"/profile.jpg");
 for(const bad of [null,"../profile.jpg","",uid+"/other"])assert.throws(()=>photoPath(bad));
});
test("allow only bounded raster input and crop center",()=>{
 validatePhotoInput({type:"image/jpeg",size:12*1024*1024});
 for(const bad of [{type:"image/svg+xml",size:2},{type:"image/jpeg",size:0},{type:"image/png",size:13*1024*1024}])assert.throws(()=>validatePhotoInput(bad));
 assert.deepEqual(photoCrop(1000,500),{x:250,y:0,size:500});
 assert.deepEqual(photoCrop(500,1000),{x:0,y:250,size:500});
 assert.throws(()=>photoCrop(10000,10000));
 assert.equal(MAX_PHOTO_BYTES,262144);
});
test("photo UI explains automatic use and does not expose public storage links",()=>{
 const panel=readFileSync(new URL("./painel.html",import.meta.url),"utf8");
 assert.match(panel,/compartilhada automaticamente/);
 assert.match(panel,/\/functions\/v1\/courier-profile-upload/);
 assert.doesNotMatch(panel,/storage\.from\(PHOTO_BUCKET\)\.upload/);
 assert.match(panel,/storage\.from\(PHOTO_BUCKET\)\.remove\(\[photoPath\(user\)\]/);
 assert.doesNotMatch(panel,/getPublicUrl\(photoPath/);
 assert.match(panel,/URL\.revokeObjectURL\(profilePhotoUrl\)/);
});
test("storage candidate remains private and isolates anonymous and authenticated callers",()=>{
 const sql=readFileSync(new URL("../docs/sql/courier-profile-photo-candidate.sql",import.meta.url),"utf8");
 assert.match(sql,/'courier-profile-photos','courier-profile-photos',false,262144/);
 assert.match(sql,/as restrictive for all to anon/);
 assert.match(sql,/as restrictive for insert to authenticated/);
 assert.match(sql,/as restrictive for update to authenticated/);
 assert.match(sql,/grant execute on function public\.pitacco_reserve_courier_photo_upload\(uuid\) to service_role/);
 assert.match(sql,/name=\(select auth.uid\(\)\)::text\|\|'\/profile.jpg'/);
 assert.match(sql,/pitacco_courier_session_ready\(\)/);
});

test("customer photo uses an expiring order token and no storage path reaches browser",()=>{
 const sql=readFileSync(new URL("../docs/sql/courier-profile-photo-candidate.sql",import.meta.url),"utf8");
 const proxy=readFileSync(new URL("../supabase/functions/courier-tracking-photo/index.ts",import.meta.url),"utf8");
 const tracking=readFileSync(new URL("../marketing/acompanhar.html",import.meta.url),"utf8");
 assert.match(sql,/tracking:=public\.pitacco_track_public_order\(p_token\)/);
 assert.match(sql,/pc\.expires_at>now\(\)/);
 assert.match(sql,/d\.status='retirada'/);
 assert.match(sql,/grant execute on function public\.pitacco_tracking_courier_photo_path\(uuid\) to service_role/);
 assert.match(proxy,/if\(await resolvePath\(\)!==path\)return empty\(\)/);
 assert.match(proxy,/"Cache-Control": "private, no-store/);
 assert.match(tracking,/void refreshCourierIdentity\(data\)/);
 assert.match(tracking,/body:JSON\.stringify\(\{token\}\)/);
 assert.match(tracking,/clearCourierIdentity\(\);renderLocation\(null\)/);
});
test("Android picker is restricted to first-party profile and raster content",()=>{
 const native=readFileSync(new URL("./android-app/app/src/main/java/br/com/pitacco/entregador/MainActivity.java",import.meta.url),"utf8");
 assert.match(native,/onShowFileChooser/);
 assert.match(native,/HOST\.equalsIgnoreCase\(origin\.getHost\(\)\)/);
 assert.match(native,/Intent\.ACTION_OPEN_DOCUMENT/);
 assert.match(native,/setAllowFileAccess\(false\)/);
 assert.match(native,/"content"\.equalsIgnoreCase\(uri\.getScheme\(\)\)/);
});

test("upload is authenticated, bounded and re-encoded before storage",()=>{
 const upload=readFileSync(new URL("../supabase/functions/courier-profile-upload/index.ts",import.meta.url),"utf8");
 const sanitizer=readFileSync(new URL("../supabase/functions/courier-profile-upload/canonical-photo.ts",import.meta.url),"utf8");
 assert.match(sanitizer,/npm:jpeg-js@0\.4\.4/);
 assert.match(upload,/canonicalCourierPhoto\(bytes.subarray\(0,length\)\)/);
 assert.match(upload,/\/auth\/v1\/user/);
 assert.match(upload,/pitacco_courier_session_ready/);
 assert.match(upload,/pitacco_reserve_courier_photo_upload/);
 assert.match(upload,/length\+value.length>MAX/);
 assert.match(sanitizer,/tolerantDecoding:false,maxResolutionInMP:1,maxMemoryUsageInMB:24/);
 assert.match(sanitizer,/jpeg\.encode\(\{width:512,height:512,data:decoded.data\}/);
 assert.match(upload,/actor\.toLowerCase\(\)\+"\/profile.jpg"/);
 assert.doesNotMatch(upload,/getPublicUrl/);
});

test("new photo selection works even when previous photo lookup is unavailable",()=>{
 assert.equal(photoControls({user:uid,busy:false,loaded:false,exists:false}).chooseDisabled,false);
 assert.equal(photoControls({user:uid,busy:true,loaded:false,exists:false}).chooseDisabled,true);
 assert.equal(photoControls({user:null,busy:false,loaded:false,exists:false}).chooseDisabled,true);
 assert.equal(photoControls({user:uid,busy:false,loaded:false,exists:true}).canRemove,false);
 assert.equal(photoControls({user:uid,busy:false,loaded:true,exists:true}).canRemove,true);
 assert.equal(photoObjectMissing({statusCode:"400",message:"Object not found"}),true);
 assert.equal(photoObjectMissing({statusCode:"404",message:"Bucket not found"}),false);
 assert.equal(photoObjectMissing({statusCode:"503",message:"Service unavailable"}),false);
 const panel=readFileSync(new URL("./painel.html",import.meta.url),"utf8");
 assert.match(panel,/if\(!file\|\|!profilePhotoUser\|\|profilePhotoBusy\)return/);
 assert.match(panel,/session\.user\.id!==user/);
 assert.match(panel,/profilePhotoRetryAt=Date\.now\(\)\+15000/);
});
