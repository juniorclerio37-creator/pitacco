import jpeg from "npm:jpeg-js@0.4.4";
import {canonicalCourierPhoto,MAX} from "./canonical-photo.ts";
function assert(value:unknown,message:string){if(!value)throw Error(message);}
Deno.test("re-encode 512x512 JPEG and remove embedded comments",()=>{
 const pixels=new Uint8Array(512*512*4).fill(127);
 const source=new Uint8Array(jpeg.encode({width:512,height:512,data:pixels,comments:["private-metadata-fixture"]},85).data);
 const output=canonicalCourierPhoto(source);
 const result=jpeg.decode(output,{useTArray:true,tolerantDecoding:false});
 assert(result.width===512&&result.height===512,"invalid output size");
 assert(!new TextDecoder().decode(output).includes("private-metadata-fixture"),"metadata leaked");
 assert(output.length<=MAX,"exceeds storage limit");
});
Deno.test("reject bogus, truncated, oversize and wrong-dimension files",()=>{
 const wrong=new Uint8Array(jpeg.encode({width:16,height:16,data:new Uint8Array(16*16*4)},80).data);
 for(const bytes of [new Uint8Array([255,216,255,217]),new Uint8Array(MAX+1),wrong,wrong.subarray(0,wrong.length-2)]){
  let rejected=false;try{canonicalCourierPhoto(bytes)}catch{rejected=true;}
  assert(rejected,"invalid image accepted");
 }
});
