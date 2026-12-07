import test from 'node:test';
import assert from 'node:assert/strict';
import {buildNavigationUrl,buildBatchNavigationUrl,routeTarget,routeDestination} from './navigation.mjs';

const first={id:'pedido-A',address:'Rua das Acácias, 123, Nova Iguaçu, RJ, Brasil',
  latitude:-22.75,longitude:-43.45};
const second={id:'pedido-B',address:'Avenida Central, 900, Rio de Janeiro, RJ, Brasil',
  latitude:-22.91,longitude:-43.17};

test('Google Maps gets the exact destination of the tapped delivery',()=>{
 const a=new URL(buildNavigationUrl(first,'google','address'));
 const b=new URL(buildNavigationUrl(second,'google','address'));
 assert.equal(a.searchParams.get('destination'),first.address);
 assert.equal(b.searchParams.get('destination'),second.address);
 assert.notEqual(a.href,b.href);
 assert.equal(a.searchParams.get('dir_action'),'navigate');
});
test('Waze gets the selected delivery address via universal link',()=>{
 const a=new URL(buildNavigationUrl(first,'waze','address'));
 const b=new URL(buildNavigationUrl(second,'waze','address'));
 assert.equal(a.hostname,'waze.com');
 assert.equal(a.searchParams.get('q'),first.address);
 assert.equal(b.searchParams.get('q'),second.address);
 assert.equal(a.searchParams.get('navigate'),'yes');
});
test('Waze navigation uses verified coordinates when selected',()=>{
 const a=new URL(buildNavigationUrl(first,'waze','coords'));
 assert.equal(a.searchParams.get('ll'),'-22.75,-43.45');
 assert.equal(a.searchParams.get('q'),null);
 assert.equal(routeDestination(first,'coords'),'-22.75,-43.45');
});
test('route falls back to real order address, never 0,0 or empty coordinates',()=>{
 const d={id:'pedido-C',address:'Rua Nova, 25, Nova Iguaçu, RJ',latitude:0,longitude:0};
 assert.equal(routeTarget(d,'coords').value,d.address);
 assert.equal(new URL(buildNavigationUrl(d,'waze','coords')).searchParams.get('q'),d.address);
 assert.equal(buildNavigationUrl({id:'empty',address:''},'google'),null);
 assert.equal(buildNavigationUrl(first,'unsupported'),null);
});
test('malformed coordinate values fall back to the exact address',()=>{
 for(const latitude of [' ',true,Infinity,91]){
  const delivery={...first,latitude};
  assert.equal(routeTarget(delivery,'coords').value,first.address);
 }
});
test('a delivery with coordinates only can open the selected navigation provider',()=>{
 const delivery={id:'coords-only',latitude:second.latitude,longitude:second.longitude};
 const google=new URL(buildNavigationUrl(delivery,'google','address'));
 const waze=new URL(buildNavigationUrl(delivery,'waze','address'));
 assert.equal(google.searchParams.get('destination'),'-22.91,-43.17');
 assert.equal(waze.searchParams.get('ll'),'-22.91,-43.17');
});

test('percurso Google Maps segue a ordem de até quatro paradas no Android',()=>{
 const stops=[first,second,{id:'pedido-C',address:'Rua B, 40, RJ'}];
 const url=buildBatchNavigationUrl(stops,'google','address');
 const data=new URL(url);
 assert.equal(data.searchParams.get('destination'),stops[2].address);
 assert.deepEqual(data.searchParams.get('waypoints').split('|'),[first.address,second.address]);
 assert.equal(data.searchParams.get('dir_action'),'navigate');
});
test('link Waze e lotes longos continuam navegando parada a parada',()=>{
 const stops=[first,second,first,second,first];
 assert.equal(buildBatchNavigationUrl([first,second],'waze'),null);
 assert.equal(buildBatchNavigationUrl(stops,'google'),null);
 assert.equal(buildBatchNavigationUrl([first],'google'),null);
 assert.equal(buildBatchNavigationUrl([first,{id:'empty',address:''}],'google'),null);
});

test('iFood routes prioritize the delivery point in Google Maps and Waze even in address mode',()=>{
 const d={...first,source:'ifood'};
 assert.equal(new URL(buildNavigationUrl(d,'google','address')).searchParams.get('destination'),'-22.75,-43.45');
 assert.equal(new URL(buildNavigationUrl(d,'waze','address')).searchParams.get('ll'),'-22.75,-43.45');
 assert.equal(routeTarget({...d,latitude:0,longitude:0}).value,d.address);
 const batch=new URL(buildBatchNavigationUrl([second,d],'google','address'));
 assert.equal(batch.searchParams.get('destination'),'-22.75,-43.45');
 assert.equal(batch.searchParams.get('waypoints'),second.address);
});
