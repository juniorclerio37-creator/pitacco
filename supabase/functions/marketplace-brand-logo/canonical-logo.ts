// Same pinned JPEG decoder already used by courier-profile-upload.
import jpeg from "npm:jpeg-js@0.4.4";
export const MAX_LOGO=1048576;
export function canonicalMarketplaceLogo(bytes:Uint8Array):Uint8Array{
 if(bytes.length<4||bytes.length>MAX_LOGO||bytes[0]!==255||bytes[1]!==216||bytes[bytes.length-2]!==255||bytes[bytes.length-1]!==217)throw Error('invalid image');
 const decoded=jpeg.decode(bytes,{useTArray:true,formatAsRGBA:true,tolerantDecoding:false,maxResolutionInMP:2,maxMemoryUsageInMB:40});
 if(!Number.isInteger(decoded.width)||!Number.isInteger(decoded.height)||decoded.width<1||decoded.height<1||decoded.width>1024||decoded.height>1024||decoded.data.length!==decoded.width*decoded.height*4)throw Error('invalid dimensions');
 const output=new Uint8Array(jpeg.encode({width:decoded.width,height:decoded.height,data:decoded.data},85).data);
 if(output.length<4||output.length>MAX_LOGO)throw Error('invalid output');
 return output;
}
