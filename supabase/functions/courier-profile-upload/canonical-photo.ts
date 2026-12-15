import jpeg from "npm:jpeg-js@0.4.4";
export const MAX=262144;
export function canonicalCourierPhoto(bytes:Uint8Array):Uint8Array{
 if(bytes.length<4||bytes.length>MAX||bytes[0]!==255||bytes[1]!==216||bytes[bytes.length-2]!==255||bytes[bytes.length-1]!==217)throw Error("invalid JPEG");
 const decoded=jpeg.decode(bytes,{useTArray:true,formatAsRGBA:true,tolerantDecoding:false,maxResolutionInMP:1,maxMemoryUsageInMB:24});
 if(decoded.width!==512||decoded.height!==512||decoded.data.length!==512*512*4)throw Error("invalid dimensions");
 const output=new Uint8Array(jpeg.encode({width:512,height:512,data:decoded.data},80).data);
 if(output.length>MAX)throw Error("oversize output");
 return output;
}
