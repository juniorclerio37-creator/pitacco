import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { chromium } from '../web/node_modules/playwright/index.mjs';

const dashboard = 'http://localhost:4180';
const api = 'https://pitacco-fixture.supabase.co';
const adminPortal='https://admin.pitacco.com.br';
const realApi='https://mdevzehqcpcgxspwbiyz.supabase.co';
const keys=['alertas','estoque','cardapio','clientes','fideliza','financeiro','caixa','relatorios','motoboys','integracoes','agendamento'];
const user = { id: '10000000-0000-0000-0000-000000000001', aud: 'authenticated', email: 'teste@example.invalid' };
const store = { id: '20000000-0000-0000-0000-000000000001', name: 'Loja de Teste', plan: 'saas', address:'Rua Central',address_number:'100',neighborhood:'Centro',city:'Nova Iguacu',state:'RJ',postal_code:'26000-000',latitude:-22.71,longitude:-43.4 };
const readOnlyStore = { id: '20000000-0000-0000-0000-000000000002', name: 'Loja sem gestão', plan: 'saas' };
const desktopSecondStore={...store,id:'20000000-0000-0000-0000-000000000003',name:'Segunda loja Windows'};
const fixtureUsername = '00000000001';
const adminToken = [ {alg:'HS256'}, {sub:user.id, exp:Math.floor(Date.now()/1000)+3600} ]
  .map(part=>Buffer.from(JSON.stringify(part)).toString('base64url')).join('.')+'.Zml4dHVyZQ';
const browser = await chromium.launch({ executablePath: process.env.PITACCO_CHROMIUM });

try {
  for (const width of [375, 768, 1440]) {
    const page = await browser.newPage({ viewport: { width, height: 900 } });
    page.setDefaultTimeout(30000);
    page.setDefaultNavigationTimeout(30000);
    console.log('RUN dashboard',width);
    const errors = [];
    const submittedSuggestions=[];
    const windowsPings=[];
    let ifoodOrder=null;
    let windowsSwitchFixture=false, startupReads=0;
    const secondOrder={id:'30000000-0000-0000-0000-000000000093',store_id:desktopSecondStore.id,source:'ifood',status:'pending',gross:39,fees:0,created_at:new Date().toISOString(),receipt:{display_number:'SEG-93',customer:'Cliente da segunda loja',items:[]}};
    let logisticsOrders=[],logisticsDeliveries=[];
    let flowGpsFresh=false, readyConfirmationEnabled=false, readyWrites=0;
    const flowOrder={id:'30000000-0000-0000-0000-000000000050',store_id:store.id,source:'proprio',
      status:'pending',gross:28,created_at:new Date().toISOString(),
      receipt:{display_number:'D-FLUXO',customer:'Cliente do fluxo',logistics:'loja',
        phone:'(21) 99999-0000',payment:'dinheiro',amount_to_collect:28,change_for:50,
        address:{street:'Rua do Teste',number:'50'},items:[{name:'Açaí do fluxo',quantity:1,total:28,
          modifiers:[{name:'Banana',quantity:1}],notes:'Sem calda'}]}};
    const flowDelivery={id:'40000000-0000-0000-0000-000000000050',order_id:flowOrder.id,store_id:store.id,
      logistics_provider:'loja',status:'pendente',courier_id:null};
    const flowCourier={id:'50000000-0000-0000-0000-000000000050',name:'Motoboy de teste',fleet_type:'propria',available:true};
    let adminMode=false,moduleEnabled=true,ownerMigrationApplied=false,readOnlyChecks=0,failFeatureCheck=false;
    const catalog=[];
    const productId='70000000-0000-0000-0000-000000000001';
    const merchantProduct={id:'70000000-0000-0000-0000-000000000002',store_id:store.id,
      name:'Açaí para editar',price:16.5,cost:0,category:'Açaí',menu_active:true};
    const merchantGroup={id:'70000000-0000-0000-0000-000000000003',name:'Frutas',min:0,max:1,options:[]};
    const menuSettings={slug:'loja-teste',enabled:false,delivery_enabled:true,pickup_enabled:false,delivery_fee:5,
      payment_methods:['dinheiro'],pix_instructions:'',preparation_minutes:30};
    const launchRuns=[];
    let storeHoursVersion=0,storeHoursPaused=false,storeAcceptsScheduled=false;
    let storeHoursRows=Array.from({length:7},(_,i)=>({weekday:i+1,slot:1,opens_minute:0,closes_minute:1440}));
    const hoursState=()=>({periods:storeHoursRows,paused:storeHoursPaused,revision:storeHoursVersion,
      manager_configured:storeHoursVersion>0,
      current:{open:!storeHoursPaused,paused:storeHoursPaused,manager_configured:storeHoursVersion>0,accepts_scheduled:storeAcceptsScheduled,scheduling_available:storeAcceptsScheduled&&!storeHoursPaused,reason:storeHoursPaused?'paused':'open',timezone:'America/Sao_Paulo'}});
    const diagnostic=()=>({run_type:'read_only_diagnostic',checked_at:new Date().toISOString(),store_id:store.id,
      configured:true,basic_ready:false,fully_homologated:false,catalog_url:'https://pitacco.com.br/loja-teste',
      checks:{identity:'ok',address:'ok',products:'ok',payments:'ok',fulfillment:'ok',delivery_rules:'ok',
        catalog_link:'ok',catalog_live:'ok',checkout_configuration:'ok',
        opening_hours:storeHoursVersion>0?'ok':'action',printer_configuration:'optional',
        print_on_paper:'manual',notifications_on_device:'manual',order_to_delivery:'manual',
        marketplace_integrations:'optional'},counts:{products:1,printers_bound:0}});
    let studioDraft={theme:'moderno',primary:'#e86b23',secondary:'#7b4e37',background:'#f9f5f1',
      paper:'#ffffff',foreground:'#30251f',hero:'#40221f',highlight:'#fff0e0',layout:'lista',radius:20,
      font:'sistema',photo_size:'medio',show_descriptions:true,slogan:'Cardápio digital',instagram:'',
      logo_path:'',cover_path:'',banners:[]};
    let studioPublished=null,studioDraftVersion=0,studioPublishedVersion=0,studioHistory=[];
    let studioNetworkFailOnce=true;
    const evidence=[],food99Evidence=[];
    let shippingStatusReads=0;
    const ingredients = [];
    const movements = [];
    const settlements=[];
    const settlementId='50000000-0000-0000-0000-000000000001';
    const costOrder={order_id:'30000000-0000-0000-0000-000000000003',reference:'D-182',channel:'Delivery próprio',
      created_at:new Date().toISOString(),gross:100,fees:10,direct_cost:null,result:null};
    const appointment = {
      id:'30000000-0000-0000-0000-000000000002', store_id:store.id, status:'pending',
      source:'proprio', gross:30, fees:0, created_at:new Date().toISOString(),
      scheduled_for:new Date(Date.now()+7_200_000).toISOString(),
      scheduled_release_at:new Date(Date.now()+5_400_000).toISOString(),
      receipt:{display_number:'D-181',customer:'Cliente agendado',items:[],payment:'pix_manual'}
    };
    let tabletFixtureAcceptance='manual';
    const pendingOrder = {
      id:'30000000-0000-0000-0000-000000000001', store_id:store.id, status:'pending',
      source:'proprio', gross:25, fees:0, created_at:new Date().toISOString(),
      receipt:{display_number:'D-180',customer:'Cliente do pedido',items:'Formato antigo',payment:'pix_manual'}
    };
    page.on('pageerror', error => errors.push(error.message));
    page.on('console',message=>{if(message.type()==='error'&&!message.text().startsWith('Failed to load resource'))console.log(message.text());});
    await page.addInitScript(({ api,storeId,width,dashboard }) => {
      if(window!==window.top)return;
      localStorage.setItem('dg.supabase.url', api);
      localStorage.setItem('dg.supabase.key', 'sb_publishable_fixture_only_123456');
      localStorage.setItem('pitacco:print-options:'+storeId,'{preferência inválida');
      if(width===1440&&location.origin===dashboard){
        window.orderTones=0;
        window.AudioContext=class {
          state='suspended';currentTime=0;destination={};
          async resume(){this.state='running';}
          async close(){this.state='closed';}
          createOscillator(){return {frequency:{setValueAtTime(){}},connect(){},start(){window.orderTones++;},stop(){}};}
          createGain(){return {gain:{setValueAtTime(){},exponentialRampToValueAtTime(){}},connect(){}};}
        };
      }
      if(width===375&&location.origin===dashboard){
        const getItem=Storage.prototype.getItem;
        Storage.prototype.getItem=function(key){
          if(key==='pitacco:receipt:'+storeId)throw new DOMException('Armazenamento indisponível','SecurityError');
          return getItem.call(this,key);
        };
      }
      if(width===768&&location.origin===dashboard){
        const randomUUID=Crypto.prototype.randomUUID;
        delete Crypto.prototype.randomUUID;
        window.restoreFixtureUUID=()=>{Crypto.prototype.randomUUID=randomUUID;};
      }
    }, { api,storeId:store.id,width,dashboard });

    let highlightStoreDelivery=false;
    let storePointWrites=0;
    let mapTilesOffline=false;
    let externalMapScriptRequests=0;
    await page.route('**/*', async route => {
      const { pathname, origin, searchParams } = new URL(route.request().url());
      if(origin==='https://unpkg.com'){externalMapScriptRequests++;return route.abort();}
      if(origin==='https://viacep.com.br'||origin==='https://brasilapi.com.br')throw Error('Merchant must not access a CEP provider directly');
      if(origin==='https://tile.openstreetmap.org'){
        if(mapTilesOffline)return route.abort();
        // Deterministic one-pixel PNG stands in for the real network tile.
        return route.fulfill({contentType:'image/png',body:Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==','base64')});
      }
      if(origin==='https://api.github.com' && pathname==='/repos/juniorclerio37-creator/pitacco/releases'){
        return route.fulfill({headers:{'access-control-allow-origin':'*'},json:[{
          tag_name:'pitacco-windows-123abc456def',name:'Pitacco Windows · v0.12.51 · 123abc456def',draft:false,prerelease:false,
          published_at:'2026-11-17T16:00:00Z',
          assets:[{name:'Pitacco-Windows-Setup.exe',size:18200000,
            browser_download_url:'https://github.com/juniorclerio37-creator/pitacco/releases/download/pitacco-windows-123abc456def/Pitacco-Windows-Setup.exe'}]
        },{
          tag_name:'pitacco-pedidos-v1.0.0-9e3b948b4f2d',name:'Pitacco Pedidos v1.0.0',draft:false,prerelease:false,
          published_at:'2026-12-03T19:53:26Z',assets:[{name:'Pitacco-Pedidos-1.0.0.apk',size:3015837,browser_download_url:'https://github.com/juniorclerio37-creator/pitacco/releases/download/pitacco-pedidos-v1.0.0-9e3b948b4f2d/Pitacco-Pedidos-1.0.0.apk'}]
        }]});
      }
      if (origin === dashboard && (pathname === '/app/' || /^\/(assets\/[A-Za-z0-9_.-]+|pitacco-brand-013\.svg|pitacco-windows-icon\.svg)$/.test(pathname))) {
        const file = pathname === '/app/' ? '/app/index.html' : pathname;
        const contentType = { html:'text/html', js:'text/javascript', css:'text/css', svg:'image/svg+xml' }[file.split('.').at(-1)];
        return route.fulfill({ contentType, body: await readFile(new URL('../web/dist' + file, import.meta.url)) });
      }
      if(origin===adminPortal&&(pathname==='/'||/^\/(assets\/[A-Za-z0-9_.-]+|pitacco-brand-013\.svg)$/.test(pathname))){
        const file=pathname==='/'?'/index.html':pathname;
        const contentType={html:'text/html',js:'text/javascript',css:'text/css',svg:'image/svg+xml'}[file.split('.').at(-1)];
        return route.fulfill({contentType,body:await readFile(new URL('../web/dist-admin'+file,import.meta.url))});
      }
      if (origin !== api && origin !== realApi) return route.abort();
      const headers = {
        'access-control-allow-origin': origin===realApi?adminPortal:dashboard,
        'access-control-allow-headers': 'authorization,apikey,content-type,x-client-info,x-supabase-api-version,prefer',
        'access-control-allow-methods': 'GET,POST,OPTIONS'
      };
      if (route.request().method() === 'OPTIONS') return route.fulfill({ status: 204, headers });
      if(windowsSwitchFixture&&pathname.startsWith('/rest/v1/rpc/')&&route.request().method()==='POST'){
        const payload=route.request().postDataJSON();
        if(payload?.p_store===desktopSecondStore.id||payload?.s===desktopSecondStore.id){
          if(pathname.endsWith('/is_store_manager'))return route.fulfill({headers,json:true});
          if(pathname.endsWith('/pitacco_daily_operational_orders'))return route.fulfill({headers,json:[secondOrder]});
          if(pathname.endsWith('/pitacco_store_identity'))return route.fulfill({headers,json:{store_id:desktopSecondStore.id,logo_path:null,legacy_logo_url:null}});
          if(pathname.endsWith('/pitacco_windows_ping')){assert.equal(payload.p_device,'fixture-device');windowsPings.push(payload);return route.fulfill({headers,json:{received:true}})}
          if(pathname.endsWith('/pitacco_windows_watch_start'))return route.fulfill({headers,json:'a'.repeat(64)});
          if(pathname.endsWith('/pitacco_windows_connection'))return route.fulfill({headers,json:{status:'connected'}});
          if(pathname.endsWith('/pitacco_auto_print_status'))return route.fulfill({headers,json:false});
          return route.fulfill({headers,json:[]});
        }
      }
      if(pathname==='/functions/v1/platform-owner-login'){
        assert.equal(origin,realApi);
        const {username,password}=route.request().postDataJSON();
        assert.equal(username,fixtureUsername);
        if(password!=='senha-de-teste')return route.fulfill({headers,status:401});
        return route.fulfill({headers,json:{access_token:adminToken,refresh_token:'fixture-owner-refresh'}});
      }
      if(pathname==='/auth/v1/user'&&origin===realApi)return route.fulfill({headers,json:user});
      if(pathname==='/rest/v1/rpc/pitacco_marketplace_accounts_v2'){
        const {p_store,p_provider}=route.request().postDataJSON();
        return route.fulfill({headers,json:p_store===store.id&&p_provider==='99food'?[{id:'99000000-0000-4000-8000-000000000001',store_id:store.id,provider:'99food',slot:1,state:'authorized',name:'Loja principal'},{id:'99000000-0000-4000-8000-000000000002',store_id:store.id,provider:'99food',slot:2,state:'pending',name:'Loja secundária'}]:[]});
      }
      if(pathname==='/rest/v1/rpc/pitacco_merchant_99food_review_v2'){
        const {p_store}=route.request().postDataJSON();
        return route.fulfill({headers,json:p_store===store.id?[{id:'99000000-0000-4000-8000-000000000001',verified:true,scope_enabled:true},{id:'99000000-0000-4000-8000-000000000002',review_state:'pending',verified:false,scope_enabled:false}]:[]});
      }
      if(pathname==='/rest/v1/rpc/pitacco_merchant_integration_catalog')return route.fulfill({headers,json:[{provider:'keeta',connector_ready:true,production_approved:true,platform_enabled:true,store_eligible:true,connected:true,credentials_verified:true,store_enabled:true,revision:1}]});
      if(pathname==='/rest/v1/rpc/pitacco_merchant_integration_visibility')return route.fulfill({headers,json:['99food','keeta']});
      if(pathname==='/rest/v1/rpc/pitacco_list_products_with_beverage'){
        assert.equal(route.request().postDataJSON().p_store_id,store.id);
        return route.fulfill({headers,json:catalog});
      }
      if(pathname==='/rest/v1/acceptance_settings')return route.fulfill({headers,json:[{source:'proprio',mode:tabletFixtureAcceptance,enabled:true}]});
      if(pathname==='/rest/v1/products')return route.fulfill({headers,json:[merchantProduct]});
      if(pathname==='/rest/v1/rpc/pitacco_list_complements'){
        assert.deepEqual(route.request().postDataJSON(),{p_store_id:store.id,p_product_id:merchantProduct.id});
        return route.fulfill({headers,json:[merchantGroup]});
      }
      if(pathname==='/rest/v1/rpc/pitacco_save_option'){
        const input=route.request().postDataJSON();
        const id='70000000-0000-0000-0000-000000000004';
        const updating=merchantGroup.options.length>0;
        assert.deepEqual(input,{p_store_id:store.id,p_group_id:merchantGroup.id,p_option_id:updating?id:null,
          p_name:'Banana',p_price:updating?3:2.5,p_available:!updating});
        merchantGroup.options=[{id,name:input.p_name,price:input.p_price,available:input.p_available}];
        return route.fulfill({headers,json:id});
      }
      if(pathname==='/rest/v1/rpc/pitacco_save_product_with_beverage'){
        assert.ok(adminMode);
        const input=route.request().postDataJSON();
        assert.deepEqual(input,{p_store_id:store.id,p_product_id:null,p_name:'Açaí 500 ml',p_category:'Açaí',
          p_description:'',p_price:16.5,p_cost:0,p_menu_active:true,p_sealed_beverage:false});
        catalog.push({id:productId,name:input.p_name,category:input.p_category,description:'',
          price:input.p_price,cost:input.p_cost,menu_active:input.p_menu_active,
           sealed_industrial_beverage:input.p_sealed_beverage});
        return route.fulfill({headers,json:productId});
      }
      if(pathname==='/rest/v1/rpc/pitacco_storefront_link'){
        const {p_store}=route.request().postDataJSON();
        return route.fulfill({headers,json:p_store===store.id?{slug:menuSettings.slug,enabled:true}:{slug:'outra-loja',enabled:false}});
      }
      if(pathname==='/rest/v1/public_menu_settings'){
        assert.equal(new URL(route.request().url()).searchParams.get('store_id'),'eq.'+store.id);
        return route.fulfill({headers,json:[{...menuSettings,enabled:true}]});
      }
      if(pathname==='/rest/v1/pitacco_delivery_pricing'){
        return route.fulfill({headers,json:[]});
      }
      if(pathname==='/rest/v1/rpc/pitacco_save_delivery_zone_times'){
        const input=route.request().postDataJSON();
        assert.equal(input.p_store,store.id);
        assert.equal(input.p_radius,4);
        assert.equal(input.p_distance[0],4.5);
        assert.equal(input.p_times.length,10);
        assert.ok(input.p_times.slice(0,4).every(v=>v.min_minutes===30&&v.max_minutes===50));
        return route.fulfill({headers,json:{saved:true,enabled:true,mode:'circle'}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_support_help_capabilities')return route.fulfill({headers,json:{attachments:true,feedback:true}});
      if(pathname==='/rest/v1/rpc/pitacco_help_feedback'){
        const body=route.request().postDataJSON();assert.deepEqual(body,{p_store:store.id,p_article:'publish',p_helpful:true});return route.fulfill({headers,json:true});
      }
      if(pathname==='/rest/v1/rpc/pitacco_support_create_with_image'){
        const input=route.request().postDataJSON();
        assert.equal(input.p_store,store.id);assert.equal(input.p_mime,'image/png');
        assert.equal(input.p_image,'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aC9kAAAAASUVORK5CYII=');
        assert.equal(input.p_subject,'Pedido não localizado');
        assert.ok(input.p_description.includes('Número do pedido: 12345'));
        const id='98000000-0000-0000-0000-000000000004';
        submittedSuggestions.unshift({id,subject:input.p_subject,category:input.p_category,status:'open',updated_at:new Date().toISOString()});
        return route.fulfill({headers,json:id});
      }
      if(pathname==='/rest/v1/rpc/pitacco_support_details'){
        const input=route.request().postDataJSON();assert.equal(input.p_ticket,'98000000-0000-0000-0000-000000000004');
        return route.fulfill({headers,json:{ticket:{id:input.p_ticket,subject:'Pedido não localizado',status:'open'},messages:[{id:'fixture-message',body:'Pedido não apareceu no painel.',created_at:new Date().toISOString(),event_type:'message',from_admin:false}]}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_support_image'){
        const input=route.request().postDataJSON();assert.equal(input.p_ticket,'98000000-0000-0000-0000-000000000004');
        return route.fulfill({headers,json:{mime:'image/png',base64:'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aC9kAAAAASUVORK5CYII='}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_support_list'){
        const input=route.request().postDataJSON();
        assert.equal(input.p_store,store.id);
        return route.fulfill({headers,json:{rows:submittedSuggestions,has_more:false}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_support_create'){
        const input=route.request().postDataJSON();
        assert.equal(input.p_store,store.id);
        if(input.p_subject.startsWith('Sugestão · ')){
          assert.equal(input.p_category,'integracoes');
          assert.equal(input.p_subject,'Sugestão · Nova integração: Integração de testes');
          assert.equal(input.p_description,'Gostaria de uma nova integração para facilitar a operação.');
          submittedSuggestions.push({id:'98000000-0000-0000-0000-000000000002',subject:input.p_subject,category:input.p_category,status:'open',updated_at:new Date().toISOString()});
          return route.fulfill({headers,json:submittedSuggestions.at(-1).id});
        }else{
          assert.equal(input.p_category,'entregas');
          assert.equal(input.p_subject,'Configuração das entregas');
        }
        return route.fulfill({headers,json:'98000000-0000-0000-0000-000000000001'});
      }
      if(pathname==='/rest/v1/rpc/set_dispatch_policy'){
        const input=route.request().postDataJSON();
        assert.deepEqual(input,{s:store.id,dispatch:'automatico',max_orders:3});
        store.dispatch_mode=input.dispatch;store.max_orders_per_trip=input.max_orders;
        return route.fulfill({headers,json:null});
      }
      if(pathname==='/rest/v1/rpc/pitacco_storefront_studio_state'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:{draft:studioDraft,published:studioPublished,
          draft_version:studioDraftVersion,published_version:studioPublishedVersion,
          history:studioHistory,published_at:studioPublishedVersion?new Date().toISOString():null}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_storefront_save_publish'){
        if(studioNetworkFailOnce){studioNetworkFailOnce=false;return route.abort('failed');}
        const input=route.request().postDataJSON();
        assert.equal(input.p_store,store.id);
        assert.equal(input.p_expected_draft,studioDraftVersion);
        assert.equal(input.p_expected_published,studioPublishedVersion);
        studioDraft=structuredClone(input.p_design);
        studioPublished=structuredClone(input.p_design);
        studioDraftVersion++;
        studioPublishedVersion++;
        const date=new Date().toISOString();
        studioHistory.unshift({id:null,version:studioPublishedVersion,created_at:date});
        return route.fulfill({headers,json:{
          saved:true,published:true,draft_version:studioDraftVersion,
          published_version:studioPublishedVersion,published_at:date
        }});
      }
      if(pathname==='/rest/v1/rpc/pitacco_storefront_save_draft'){
        assert.fail('O Estúdio não deve mais salvar rascunho separadamente');
        studioDraft=input.p_design;
        studioDraftVersion++;
        return route.fulfill({headers,json:{saved:true,draft_version:studioDraftVersion}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_storefront_publish'){
        assert.fail('O Estúdio não deve mais publicar em uma segunda chamada');
        studioPublishedVersion++;
        studioHistory.unshift({id:null,version:studioPublishedVersion,created_at:new Date().toISOString()});
        return route.fulfill({headers,json:{published:true,published_version:studioPublishedVersion}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_windows_ping'){
        const payload=route.request().postDataJSON();
        assert.equal(payload.p_store,store.id);
        assert.equal(payload.p_device,'fixture-device');
        windowsPings.push(payload);
        return route.fulfill({headers,json:{received:true,time:new Date().toISOString()}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_store_delivery_print_status'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:highlightStoreDelivery});
      }
      if(pathname==='/rest/v1/rpc/pitacco_set_store_delivery_print'){
        const payload=route.request().postDataJSON();
        assert.equal(payload.p_store,store.id);
        assert.equal(typeof payload.p_enabled,'boolean');
        highlightStoreDelivery=payload.p_enabled;
        return route.fulfill({headers,json:highlightStoreDelivery});
      }
      if(pathname==='/rest/v1/rpc/pitacco_auto_print_status'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:false});
      }
      if(pathname==='/rest/v1/rpc/pitacco_windows_connection'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:{
          status:'connected',app_logged_in_now:true,printer_computer_bound:true,
          bound_computer_connected:true,installation_confirmed:false,automatic_print_tested:false,
          last_seen_at:new Date().toISOString(),
          last_printer_test:{outcome:'printed',printer_name:'POS-80',paper_width:80,confirmed_at:new Date().toISOString()}
        }});
      }
      if(pathname==='/rest/v1/rpc/pitacco_store_hours_state'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:hoursState()});
      }
      if(pathname==='/rest/v1/rpc/pitacco_store_hours_save_v2'){
        const args=route.request().postDataJSON();
        assert.equal(args.p_store,store.id);
        assert.equal(args.p_expected_revision,storeHoursVersion);
        assert.ok(Array.isArray(args.p_periods));
        storeHoursRows=args.p_periods;
        storeHoursPaused=args.p_paused;
        assert.equal(typeof args.p_accepts_scheduled,'boolean');
        storeAcceptsScheduled=args.p_accepts_scheduled;
        storeHoursVersion++;
        return route.fulfill({headers,json:{saved:true,revision:storeHoursVersion,current:hoursState().current}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_store_launch_diagnostic'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:diagnostic()});
      }
      if(pathname==='/rest/v1/rpc/pitacco_store_preflight_history'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:launchRuns.map(v=>({id:v.run_id,
         created_at:v.checked_at,basic_ready:String(v.basic_ready),configured:String(v.configured)}))});
      }
      if(pathname==='/rest/v1/rpc/pitacco_store_run_preflight'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        const value={...diagnostic(),run_id:'97000000-0000-0000-0000-000000000001'};
        launchRuns.push(value);
        return route.fulfill({headers,json:value});
      }
      if(pathname==='/rest/v1/rpc/pitacco_store_readiness'){
        return route.fulfill({headers,json:{checks:{identity:true,address:true,products:true,payments:true,fulfillment:true,published:false},products:1,ready:false}});
      }
      if(pathname==='/rest/v1/pitacco_store_delivery_areas'){
        if(route.request().method()==='POST'){
          assert.deepEqual(route.request().postDataJSON(),{store_id:store.id,latitude:-22.71,longitude:-43.4,radius_m:4000,enabled:true});
          return route.fulfill({headers,status:201});
        }
        return route.fulfill({headers,json:[]});
      }
      if(pathname==='/rest/v1/pitacco_store_payment_providers'){
        if(route.request().method()==='POST'){
          const rows=route.request().postDataJSON();
          assert.deepEqual(rows,[{store_id:store.id,provider:'infinitepay',requested_enabled:true}],'Saving one provider must not modify the other providers or Mercado Pago');
          return route.fulfill({headers,status:201});
        }
        return route.fulfill({headers,json:[]});
      }
      if(pathname==='/rest/v1/rpc/pitacco_owner_menu_settings'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:menuSettings});
      }
      if(pathname==='/rest/v1/rpc/pitacco_store_ready_confirmation'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:readyConfirmationEnabled});
      }
      if(pathname==='/rest/v1/rpc/pitacco_save_store_ready_confirmation'){
        const args=route.request().postDataJSON();
        assert.equal(args.p_store,store.id);
        assert.equal(typeof args.p_enabled,'boolean');
        readyConfirmationEnabled=args.p_enabled;
        return route.fulfill({headers,json:readyConfirmationEnabled});
      }
      if(pathname==='/rest/v1/rpc/pitacco_store_delivery_code_length'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:6});
      }
      if(pathname==='/rest/v1/rpc/pitacco_save_store_delivery_code_length'){
        const args=route.request().postDataJSON();
        assert.deepEqual(args,{p_store:store.id,p_digits:5});
        return route.fulfill({headers,json:5});
      }
      if(pathname==='/rest/v1/rpc/pitacco_payment_pricing_release_status'){
        return route.fulfill({headers,json:false});
      }
      if(pathname==='/rest/v1/rpc/pitacco_payment_pricing_drafts'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:[]});
      }
      if(pathname==='/rest/v1/rpc/pitacco_save_payment_pricing_draft'){
        const input=route.request().postDataJSON();
        assert.equal(input.p_store,store.id);
        assert.equal(input.p_channel,'balcao');
        assert.equal(input.p_method,'dinheiro');
        assert.equal(input.p_adjustment_bps,250);
        assert.equal(input.p_expected_revision,0);
        return route.fulfill({headers,json:{channel:input.p_channel,method:input.p_method,adjustment_bps:input.p_adjustment_bps,processing_cost_bps:0,revision:1}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_save_storefront_publication'){
        const input=route.request().postDataJSON();assert.equal(input.p_store,store.id);
        assert.equal(Object.hasOwn(input,'p_public'),false);
        return route.fulfill({headers,json:{saved:true,enabled:input.p_enabled,delivery_enabled:input.p_delivery_enabled,pickup_enabled:input.p_pickup_enabled}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_save_payment_methods_only'){
        const input=route.request().postDataJSON();assert.equal(input.p_store,store.id);
        assert.equal(Object.hasOwn(input,'p_enabled'),false);
        return route.fulfill({headers,json:{saved:true,payment_methods:input.p_public,pdv_payment_methods:input.p_pdv,pix_instructions:input.p_pix_instructions}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_save_channel_payments'){
        const input=route.request().postDataJSON();
        assert.equal(input.p_store,store.id);
        assert.ok(Array.isArray(input.p_public)&&Array.isArray(input.p_pdv));
        return route.fulfill({headers,json:null});
      }
      if(pathname==='/rest/v1/rpc/save_public_menu_settings'){
        const input=route.request().postDataJSON();
        assert.equal(input.p_store,store.id);
        assert.equal(input.p_delivery_fee,7.50);
        return route.fulfill({headers,json:null});
      }
      if(pathname==='/rest/v1/rpc/pitacco_save_preparation_minutes'){
        assert.deepEqual(route.request().postDataJSON(),{p_store:store.id,p_minutes:45});
        return route.fulfill({headers,json:45});
      }
      if(pathname==='/rest/v1/rpc/is_admin')throw new Error('O painel do proprietário consultou a permissão legada');
      if(pathname==='/rest/v1/rpc/pitacco_my_merchant_stores'){
        startupReads++;
        if(startupReads===1){await new Promise(resolve=>setTimeout(resolve,750));return route.fulfill({headers,status:503,json:{message:'Temporary fixture gateway failure'}});}
        return route.fulfill({headers,json:windowsSwitchFixture?[store,desktopSecondStore]:width===1440?[store,readOnlyStore]:[store]});
      }
      if(pathname==='/rest/v1/rpc/is_store_manager'){
        assert.equal(origin,api);
        const {s}=route.request().postDataJSON();
        assert.ok([store.id,readOnlyStore.id].includes(s));
        if(s===readOnlyStore.id&&readOnlyChecks++===0){
          return route.fulfill({headers,status:503,json:{message:'Consulta indisponível'}});
        }
        return route.fulfill({headers,json:s===store.id});
      }
      if(pathname==='/rest/v1/rpc/pitacco_owner_plan_catalog'){
        assert.equal(origin,realApi);
        assert.equal(adminMode,true);
        return route.fulfill({headers,json:{terms_version:'fixture',plans:[
          {code:'free',name:'Completo Flex',monthly_cents:0,commission_basis_points:200,billing_cycle:'weekly',trial_days:0,grace_hours:48},
          {code:'complete',name:'Pitacco Livre',pricing_model:'merchant_chosen',minimum_monthly_cents:2990,suggested_monthly_cents:5990,monthly_cents:5990,commission_basis_points:0,billing_cycle:'monthly',trial_days:15,grace_hours:0,first_payment_grace_hours:48}
        ]}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_owner_commercial_billing_control'){
        assert.equal(origin,realApi);
        assert.equal(adminMode,true);
        return route.fulfill({headers,json:{pix_cnpj:'',pix_recipient:''}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_store_identity')return route.fulfill({headers,json:{store_id:store.id,logo_path:null,legacy_logo_url:null}});
      if(pathname==='/functions/v1/delivery-quote'&&route.request().postDataJSON()?.action==='store-point'){
        const args=route.request().postDataJSON();
        assert.deepEqual(args,{action:'store-point',store_id:store.id,latitude:-22.7105,longitude:-43.4005});
        storePointWrites++;
        return route.fulfill({headers,json:{saved:true}});
      }
      if(pathname==='/functions/v1/store-postal-lookup'){
        const args=route.request().postDataJSON();
        assert.equal(args.store_id,store.id);
        assert.match(args.cep,/^\d{8}$/);
        if(args.cep==='26070293')return route.fulfill({headers,json:{cep:args.cep,address:{address:'Rua do CEP simulado',neighborhood:'Bairro simulado',city:'Nova Iguaçu',state:'RJ'}}});
        return route.fulfill({headers,json:{error:'CEP não encontrado.'}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_store_registration'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:{...store,person_type:'cpf',document:'52998224725',responsible_name:'Titular de teste',administrative_phone:'21900000001',administrative_email:'fixture@example.invalid',whatsapp:'21900000002',payer_registered:false,instagram_url:'https://www.instagram.com/loja.teste/'}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_commercial_invoices'){
        if(origin===api)assert.equal(route.request().postDataJSON().p_store,store.id,'Lojista consulta somente as próprias faturas');
        else{assert.equal(origin,realApi);assert.equal(adminMode,true);}
        return route.fulfill({headers,json:{rows:origin===api?[{id:'89000000-0000-0000-0000-000000000001',kind:'monthly',amount_cents:5990,due_at:new Date().toISOString(),status:'open',asaas_customer_linked:false,payer_document_ready:true,asaas_reserved:false}]:[],has_more:false}});
      }
      if(pathname==='/functions/v1/pitacco-asaas-commercial-pix'){
        const input=route.request().postDataJSON();
        assert.deepEqual(input,{invoice_id:'89000000-0000-0000-0000-000000000001',method:'PIX'},'No fiscal document is requested or transmitted at payment');
        return route.fulfill({headers,json:{status:'PENDING',invoice_url:'https://www.asaas.com/i/fixture',billing_type:'PIX',payload:'fixture-pix-code'}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_owner_finance_report'){
        assert.equal(origin,realApi);
        assert.equal(adminMode,true);
        const {p_start,p_end,p_store}=route.request().postDataJSON();
        assert.match(p_start,/^\d{4}-\d{2}-\d{2}$/);
        assert.match(p_end,/^\d{4}-\d{2}-\d{2}$/);
        assert.ok([null,store.id].includes(p_store));
        return route.fulfill({headers,json:{orders:2,gross:90,payments:1,subscriptions:59.9,days:[
          {day:p_end,orders:2,gross:90,payments:1,subscriptions:59.9}
        ]}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_owner_platform_dashboard'){
        assert.equal(origin,realApi);
        assert.equal(adminMode,true);
        const {p_search,p_page}=route.request().postDataJSON();
        assert.equal(p_page,0);
        const row={id:store.id,name:store.name,subscription:'trial',orders_today:5,orders_in_progress:1,scheduled:0,deliveries_in_progress:1,couriers:1};
        return route.fulfill({headers,json:{
          updated_at:new Date().toISOString(),billing:{registered:2,trial:1,active:1,overdue:0,legacy:0,monthly_recurring_revenue:59.9},
          orders_today:8,orders:{pending:1,preparing:1,ready:0,delivering:0,scheduled:2,in_progress:2},
          channels:{proprio:5,ifood:3},couriers:{registered:4,active:3,shared:1},
          deliveries_in_progress:1,page_size:15,
          stores:p_search==='Loja sem operação'?[]:[row],matching_stores:p_search==='Loja sem operação'?0:1
        }});
      }
      if(pathname==='/rest/v1/rpc/pitacco_is_platform_owner'){
        if(!ownerMigrationApplied)return route.fulfill({headers,status:404,json:{code:'PGRST202',message:'Função indisponível'}});
        return route.fulfill({headers,json:adminMode});
      }
      if(pathname==='/rest/v1/rpc/pitacco_store_features'){
        if(failFeatureCheck)return route.fulfill({headers,status:503,json:{message:'Funções indisponíveis'}});
        const flags=Object.fromEntries(keys.map(key=>[key,key!=='estoque'||moduleEnabled]));
        return route.fulfill({headers,json:flags});
      }
      if(pathname==='/rest/v1/rpc/pitacco_owner_feature_settings'){
        assert.ok(adminMode);
        return route.fulfill({headers,json:Object.fromEntries(keys.map(key=>[key,{default_enabled:true,override:key==='estoque'&&!moduleEnabled?false:null}]))});
      }
      if(pathname==='/rest/v1/rpc/pitacco_owner_set_feature'){
        assert.ok(adminMode);
        assert.deepEqual(route.request().postDataJSON(),{p_store:store.id,p_feature:'estoque',p_enabled:false});
        moduleEnabled=false;
        return route.fulfill({headers,json:null});
      }
      if(pathname==='/rest/v1/pitacco_app_releases'){
        if(origin===api){
          assert.equal(searchParams.get('state'),'eq.published');
          assert.equal(searchParams.get('channel'),'eq.stable');
        } else assert.ok(adminMode);
        return route.fulfill({headers,json:[]});
      }
      if(pathname==='/rest/v1/rpc/pitacco_admin_homologation_results')return route.fulfill({headers,json:evidence});
      if(pathname==='/rest/v1/rpc/pitacco_admin_homologation_probe'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:{menu_slug:'loja-teste',menu_has_checkout:true,has_active_products:true,sandbox_store_linked:true}});
      }
      if(pathname==='/functions/v1/ifood-shipping'){
        assert.ok(adminMode);
        assert.deepEqual(route.request().postDataJSON(),{action:'status',store_id:store.id});
        shippingStatusReads++;
        return route.fulfill({headers,json:{client_id:'shipping-fixture-client',merchant_id:'shipping-fixture-merchant',orders:[],external_create_enabled:false}});
      }
      if(pathname==='/functions/v1/payment-homologation'){
        assert.ok(adminMode);
        const input=route.request().postDataJSON();
        assert.equal(input.store_id,store.id);
        assert.equal(input.expected_cents,1250);
        assert.ok(['pagbank','mercado_pago'].includes(input.provider));
        assert.equal(input.token,'sandbox-fixture-'+input.provider);
        return route.fulfill({headers,json:{confirmed:true,amount_matches:true,environment:'sandbox',
         amount_cents:1250,provider_status:input.provider==='pagbank'?'PAID':'approved',reference:input.reference}});
      }
      if(pathname==='/functions/v1/asaas-homologation'){
        assert.deepEqual(route.request().postDataJSON(),{store_id:store.id,payment_id:'pay_test'});
        return route.fulfill({headers,json:{outcome:'checked',confirmed:true,plan_amount:true,sandbox_enabled:true,linked:true,recorded:false}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_owner_99food_homologation'){
        assert.ok(adminMode);
        assert.equal(route.request().postDataJSON().p_store,store.id);
        const stages=Object.fromEntries(food99Evidence.map(item=>[item.scope,item.outcome]));
        return route.fulfill({headers,json:{stages,history:food99Evidence}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_admin_record_homologation'){
        assert.ok(adminMode);
        const input=route.request().postDataJSON();
        assert.equal(input.p_store,store.id);
        if(input.p_scope==='99food_entrega_propria'){
          assert.equal(input.p_outcome,'approved');
          assert.ok(input.p_request);
          food99Evidence.push({id:902,scope:input.p_scope,outcome:input.p_outcome,notes:input.p_notes,recorded_at:new Date().toISOString()});
          return route.fulfill({headers,json:902});
        }
        if(['pagbank','mercado_pago'].includes(input.p_scope)){
          assert.equal(input.p_outcome,'approved');
          assert.match(input.p_notes,/Consulta de teste/);
          assert.equal(input.p_notes.includes('sandbox-fixture-'),false);
          evidence.unshift({id:910+evidence.length,store_name:store.name,scope:input.p_scope,outcome:input.p_outcome,notes:input.p_notes,recorded_at:new Date().toISOString()});
          return route.fulfill({headers,json:910});
        }
        assert.equal(input.p_scope,'asaas');
        assert.equal(input.p_outcome,'pending');
        assert.ok(input.p_request);
        evidence.unshift({id:901,store_name:store.name,scope:input.p_scope,outcome:input.p_outcome,notes:input.p_notes,recorded_at:new Date().toISOString()});
        return route.fulfill({headers,json:901});
      }
      if (pathname === '/auth/v1/signup') return route.fulfill({ headers, json: { user: { ...user, identities: [] }, session: null } });
      if (pathname === '/auth/v1/token') {
        return route.fulfill({ headers, json: { user, access_token:'fixture-access', refresh_token:'fixture-refresh', token_type:'bearer', expires_in:3600 } });
      }
      if (pathname === '/rest/v1/profiles') return route.fulfill({ headers, json: { ...user, role:adminMode||width===375?'admin':'gestor' } });
      if (pathname === '/rest/v1/store_members') return route.fulfill({headers,json:[]});
      if(pathname==='/rest/v1/rpc/pitacco_daily_operational_orders'){
        assert.deepEqual(route.request().postDataJSON(),{p_store:store.id});
        const orders=width===375?[pendingOrder]:[pendingOrder,appointment];
        return route.fulfill({headers,json:[...orders,...logisticsOrders,...(ifoodOrder?[ifoodOrder]:[])]});
      }
      if (pathname === '/rest/v1/orders') {
        const filters = new URL(route.request().url()).searchParams;
        if(windowsSwitchFixture&&filters.get('store_id')==='eq.'+desktopSecondStore.id)return route.fulfill({headers,json:[secondOrder]});
        if(width===375 && filters.has('scheduled_release_at')){
          return route.fulfill({headers,status:400,json:{code:'42703',message:'column orders.scheduled_release_at does not exist'}});
        }
        const filter=filters.get('status');
        const orders = (width===375?[pendingOrder]:[pendingOrder,appointment]).filter(order=>!filter||filter.includes(order.status));
        if(filters.get('store_id')==='eq.'+store.id)orders.push(...logisticsOrders.filter(order=>!filter||filter.includes(order.status)));
        if(ifoodOrder&&filters.get('store_id')==='eq.'+store.id&&
           (!filter||filter.includes(ifoodOrder.status)))orders.push(ifoodOrder);
        if(width===1440&&!filter)orders.push({
          id:'30000000-0000-0000-0000-000000000009',store_id:store.id,status:'historical',
          source:'proprio',gross:99,fees:0,created_at:'Data indisponível',receipt:{display_number:'B-01'}
        });
        return route.fulfill({headers,json:orders});
      }
      if(pathname==='/rest/v1/deliveries'&&logisticsDeliveries.length)return route.fulfill({headers,json:logisticsDeliveries});
      if (pathname === '/rest/v1/pitacco_schedule_windows') {
        if(route.request().method()==='POST'){
          const days=route.request().postDataJSON();
          assert.equal(days.length,7);
          assert.equal(days[0].enabled,true);
          assert.ok(days.every(day=>day.store_id===store.id));
        }
        return route.fulfill({headers,json:[]});
      }
      if(pathname==='/rest/v1/rpc/pitacco_merchant_plan_options'){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:{plans:[{code:'free',name:'Completo Flex',monthly_cents:0,commission_basis_points:200,billing_cycle:'weekly'},{code:'complete',name:'Pitacco Livre',pricing_model:'merchant_chosen',minimum_monthly_cents:2990,suggested_monthly_cents:5990,monthly_cents:5990,commission_basis_points:0,billing_cycle:'monthly'}],requests:[],terms_version:'fixture'}});
      }
      if (['/rest/v1/rpc/pitacco_store_subscription_status','/rest/v1/rpc/pitacco_merchant_subscription_details'].includes(pathname)) {
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:{
          status:'overdue',trial_ends_at:new Date(Date.now()-3600000).toISOString(),
          orders_blocked:true,regularization_url:'https://billing.example.invalid/',plan_code:'complete',registered_monthly_amount:59.90,payments:[]
        }});
      }
      if (pathname === '/rest/v1/rpc/pitacco_operational_alerts') {
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:{
          couriers:{available:0,unavailable:2,recent_gps:0},
          events:[{code:'preparation_late',entity_id:pendingOrder.id,reference:'D-180',target:'Pedidos',event_at:new Date().toISOString()}]
        }});
      }
      if(pathname==='/rest/v1/pitacco_marketplace_settlements')return route.fulfill({headers,json:settlements});
      if(pathname==='/rest/v1/rpc/pitacco_import_marketplace_settlement'){
        const input=route.request().postDataJSON();
        assert.equal(input.p_store,store.id);
        assert.deepEqual(input.p_lines,[{external_order:'001',net:'22.50'}]);
        settlements.push({id:settlementId,provider:input.p_provider,account_reference:input.p_account,settlement_reference:input.p_reference,settled_on:input.p_settled_on});
        return route.fulfill({headers,json:settlementId});
      }
      if(pathname==='/rest/v1/rpc/pitacco_marketplace_settlement_report'){
        assert.equal(route.request().postDataJSON().p_settlement,settlementId);
        return route.fulfill({headers,json:[{external_order:'001',reported_net:22.50,recorded_net:24,difference:-1.50,status:'different'}]});
      }
      if (pathname === '/rest/v1/rpc/pitacco_period_financial_report') {
        const payload = route.request().postDataJSON();
        assert.equal(payload.p_store, store.id);
        return route.fulfill({headers,json:[
          {metric:'vendas', channel:'Delivery próprio', entries:2, amount:73},
          {metric:'recebimentos', channel:null, entries:1, amount:22}
        ]});
      }
      if(pathname==='/rest/v1/rpc/pitacco_local_service_financial_breakdown'){
        const payload=route.request().postDataJSON();
        assert.equal(payload.p_store,store.id);
        assert.match(payload.p_start,/^\d{4}-\d{2}-\d{2}$/);
        assert.match(payload.p_end,/^\d{4}-\d{2}-\d{2}$/);
        // The R$22 receipt above includes this settled tab. Supplemental
        // breakdown is informative, not another addition to the cash total.
        return route.fulfill({headers,json:{closed_count:1,base_amount:20,service_count:1,service_amount:2,increase_count:0,payment_increase:0,discount_count:0,payment_discount:0,received_amount:22,refund_count:1,refund_amount:22,net_received_amount:0}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_order_cost_breakdown'){
        const input=route.request().postDataJSON();
        assert.deepEqual(input,{p_store:store.id,p_order:costOrder.order_id});
        return route.fulfill({headers,json:{
          status:'pending',manual_goods_cost:null,automatic_goods_cost:null,
          known_partial_cost:0,missing_product_recipes:0,
          missing_option_recipes:0,missing_ingredient_prices:0,ingredients:[]
        }});
      }
      if(pathname==='/rest/v1/rpc/pitacco_cancelled_order_loss_report'){
        const input=route.request().postDataJSON();
        assert.equal(input.p_store,store.id);
        return route.fulfill({headers,json:[{
          order_id:'30000000-0000-0000-0000-000000000079',
          reference:'C-079',created_at:'2026-11-14T12:00:00Z',
          order_total:35,known_material_cost:13,recovered_cost:0,
          known_material_loss:13,complete_cost:true,
          returnable_items:[{
            product_id:'40000000-0000-0000-0000-000000000079',
            name:'Refrigerante lacrado',ordered_quantity:1,
            returned_quantity:0,available_quantity:1
          }]
        }]});
      }
      if(pathname==='/rest/v1/rpc/pitacco_confirm_sealed_beverage_return'){
        const input=route.request().postDataJSON();
        assert.deepEqual({
          p_store:input.p_store,p_order:input.p_order,
          p_product:input.p_product,p_quantity:input.p_quantity,
          p_received:input.p_received,p_sealed_intact:input.p_sealed_intact
        },{
          p_store:store.id,p_order:'30000000-0000-0000-0000-000000000079',
          p_product:'40000000-0000-0000-0000-000000000079',
          p_quantity:1,p_received:true,p_sealed_intact:true
        });
        assert.match(input.p_request,/^[0-9a-f-]{36}$/i);
        return route.fulfill({headers,json:{already:false,returned_quantity:1}});
      }
      if(pathname==='/rest/v1/rpc/pitacco_order_profit_report'){
        const input=route.request().postDataJSON();
        assert.equal(input.p_store,store.id);
        assert.equal(input.p_page,0);
        return route.fulfill({headers,json:[costOrder]});
      }
      if(pathname==='/rest/v1/pitacco_order_costs'){
        const input=route.request().postDataJSON();
        assert.deepEqual(input,{order_id:costOrder.order_id,store_id:store.id,goods_cost:'22',
          processing_fees:'3',delivery_cost:'8',other_cost:'2',merchant_discount:'5'});
        Object.assign(costOrder,input,{direct_cost:35,result:55});
        return route.fulfill({headers,status:201});
      }
      if (pathname==='/rest/v1/rpc/accept_order'&&logisticsOrders.includes(flowOrder)){
        assert.deepEqual(route.request().postDataJSON(),{p_order:flowOrder.id});
        Object.assign(flowOrder,{status:'accepted',preparation_status:'preparing'});
        logisticsDeliveries=[flowDelivery];
        return route.fulfill({headers,json:null});
      }
      if (pathname==='/rest/v1/rpc/set_order_preparation'&&logisticsOrders.includes(flowOrder)){
        assert.deepEqual(route.request().postDataJSON(),{p_order:flowOrder.id,p_status:'ready'});
        readyWrites++;
        flowOrder.preparation_status='ready';
        return route.fulfill({headers,json:null});
      }
      if(pathname==='/rest/v1/rpc/auto_assign_delivery'){
        assert.deepEqual(route.request().postDataJSON(),{s:store.id});
        return route.fulfill({headers,json:null});
      }
      if (pathname==='/rest/v1/rpc/pitacco_store_couriers'&&logisticsOrders.includes(flowOrder)){
        return route.fulfill({headers,json:[flowCourier]});
      }
      if(pathname==='/rest/v1/rpc/pitacco_store_courier_positions'&&logisticsOrders.includes(flowOrder)){
        assert.equal(route.request().postDataJSON().p_store,store.id);
        return route.fulfill({headers,json:[{courier_id:flowCourier.id,latitude:-22.711,longitude:-43.4,
          observed_at:new Date(Date.now()-(flowGpsFresh?1000:120000)).toISOString()}]});
      }
      if (pathname==='/rest/v1/rpc/assign_order_courier'&&logisticsOrders.includes(flowOrder)){
        assert.deepEqual(route.request().postDataJSON(),{p_delivery:flowDelivery.id,p_courier:flowCourier.id,p_confirm_deviation:false});
        Object.assign(flowDelivery,{status:'atribuida',courier_id:flowCourier.id});
        return route.fulfill({headers,json:null});
      }
      if (pathname === '/rest/v1/rpc/pitacco_decide_pending_order') {
        const payload = route.request().postDataJSON();
        assert.deepEqual(payload,{p_order:pendingOrder.id,p_status:'rejected',p_reason:'Item indisponível'});
        pendingOrder.status = payload.p_status;
        return route.fulfill({headers,json:null});
      }
      if(pathname==='/rest/v1/stores'){
        if(route.request().method()==='PATCH'){
          const updates=route.request().postDataJSON();
          assert.equal(updates.name,store.name);
          assert.equal(updates.phone,'21988888888');
          assert.equal(new URL(route.request().url()).searchParams.get('id'),'eq.'+store.id);
          Object.assign(store,updates);
          return route.fulfill({headers,json:{id:store.id}});
        }
        if(route.request().headers().accept?.includes('object'))return route.fulfill({headers,json:windowsSwitchFixture&&searchParams.get('id')==='eq.'+desktopSecondStore.id?desktopSecondStore:store});
        return route.fulfill({headers,json:origin===api&&width===1440?[store,readOnlyStore]:[store]});
      }
      if (pathname === '/rest/v1/couriers' && route.request().headers().accept?.includes('object')) {
        return route.fulfill({ headers, json: null });
      }
      if (pathname === '/rest/v1/pitacco_ingredients') {
        if (route.request().method() === 'POST') {
          const payload = route.request().postDataJSON();
          assert.equal(payload.store_id, store.id);
          ingredients.push({...payload, id:'fixture-ingredient', balance:0});
        }
        return route.fulfill({headers,json:ingredients});
      }
      if (pathname === '/rest/v1/pitacco_stock_movements') {
        if (route.request().method() === 'POST') {
          const payload = route.request().postDataJSON();
          assert.equal(payload.store_id, store.id);
          assert.equal(payload.ingredient_id, ingredients[0].id);
          ingredients[0].balance += payload.quantity;
          movements.push({...payload, created_at:new Date().toISOString()});
        }
        return route.fulfill({headers,json:movements});
      }
      return route.fulfill({ headers, json: [] });
    });

    await page.goto(dashboard + '/app/');
    await page.getByRole('button', { name:'Criar uma conta' }).click();
    await page.getByPlaceholder('Seu nome').fill('Pessoa Teste');
    await page.getByPlaceholder('E-mail', { exact:true }).fill(user.email);
    await page.getByPlaceholder('Senha (mínimo 6 caracteres)').fill('senha-de-teste');
    await page.getByRole('button', { name:'Cadastrar', exact:true }).click();
    await page.getByText(/confirme o cadastro pelo link enviado/).waitFor();
    await page.getByRole('heading', { name:'Entrar na plataforma' }).waitFor();
    await page.getByPlaceholder('E-mail', { exact:true }).fill(user.email);
    await page.getByPlaceholder('Senha (mínimo 6 caracteres)').fill('senha-de-teste');
    await page.getByRole('button', { name:'Entrar', exact:true }).click();
    await page.getByRole('heading',{name:'Carregando seu estabelecimento'}).waitFor();
    assert.equal(await page.getByText('Nenhuma loja vinculada',{exact:true}).count(),0);
    assert.equal(await page.getByText(/Nenhuma loja disponível para sua conta/).count(),0);
    await page.locator('.store-identity-copy').getByText(store.name, { exact:true }).waitFor({ state:'attached' });
    await page.getByRole('heading',{name:'Visão Geral',exact:true}).waitFor();

    // The original sidebar is the only prominent New Order entry point.
    const orderNavigation=page.getByRole('navigation',{name:'Menu principal'});
    if(width<=800)await page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true}).click();
    const newSale=orderNavigation.getByRole('button',{name:'Novo Pedido',exact:true});
    await newSale.waitFor();
    assert.equal(await page.locator('main').getByRole('button',{name:'Novo Pedido',exact:true}).count(),0,'No duplicate New Order button in workspace');
    assert.equal(await page.locator('.mn-new-order').count(),1,'Exactly one highlighted New Order shortcut');
    await newSale.click();
    await page.getByRole('heading',{name:'Novo Pedido',exact:true}).waitFor();
    assert.equal(await page.locator('main>header').getByRole('button',{name:'Novo Pedido',exact:true}).count(),0);
    const previousName=store.name;
    store.name='Nome atualizado em outra sessão';
    await page.evaluate(()=>window.dispatchEvent(new Event('pitacco:store-identity')));
    await page.locator('.store-identity-copy').getByText(store.name,{exact:true}).waitFor({state:'attached'});
    store.name=previousName;
    await page.evaluate(()=>window.dispatchEvent(new Event('pitacco:store-identity')));
    await page.locator('.store-identity-copy').getByText(store.name,{exact:true}).waitFor({state:'attached'});

    const navigation = page.getByRole('navigation', { name:'Menu principal' });
    if(width<=800)await page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true}).click();
    await navigation.getByRole('button',{name:'Visão Geral',exact:true}).click();
    if(width===1440){
      await navigation.getByRole('button',{name:'Operação',exact:true}).waitFor();
      for(const category of ['Operação','Clientes','Configurações']){
        const group=navigation.getByRole('button',{name:category,exact:true});
        assert.equal(await group.getAttribute('aria-expanded'),'false');
      }
      assert.equal(await navigation.getByRole('button',{name:'Pedidos',exact:true}).count(),0);
    }

    async function merchantNavigate(group,name){
      if(width<=800&&!await navigation.isVisible())await page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true}).click();
      if(group){
        const toggle=navigation.getByRole('button',{name:group,exact:true});
        await toggle.waitFor();
        if(await toggle.getAttribute('aria-expanded')==='false')await toggle.click();
      }
      await navigation.getByRole('button',{name,exact:true}).click();
      if(name!=='Visão Geral')await page.locator('.storefront-share').waitFor({state:'detached'});
    }

    if (width <= 800) {
      assert.equal(await page.locator('.pitacco-mobile-top.mn-redundant-top').isVisible(),false);
      const more=page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true});
      assert.equal(await more.getAttribute('aria-expanded'),'false');
      await more.click();
      await navigation.waitFor({state:'visible'});
      assert.equal(await more.getAttribute('aria-expanded'),'true');
      await more.click();
      await navigation.waitFor({state:'hidden'});
      assert.equal(await navigation.isVisible(), false);
      await page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true}).click();
      await navigation.waitFor({ state:'visible' });
    }
    const identity=navigation.getByRole('group',{name:'Identidade do estabelecimento'});
    await identity.waitFor({state:'visible'});
    assert.equal(await identity.locator('.mn-store-name').innerText(),store.name);
    assert.equal(await navigation.locator('.mn-logo').count(),0);
    assert.equal(await identity.getByRole('combobox',{name:'Trocar estabelecimento'}).count(),1);
    assert.equal(await navigation.getByText('Powered by Pitacco',{exact:true}).count(),1);
    const avatar=await identity.locator('.mn-store-avatar').boundingBox();
    assert.ok(avatar&&avatar.width>=75&&avatar.height>=75&&Math.abs(avatar.width-avatar.height)<2,'Store logo has a prominent square frame');
    if(width===1440){
      const search=navigation.getByRole('searchbox',{name:'Buscar funcionalidades'});
      await search.fill('fiado');
      await navigation.getByRole('button',{name:'Fiado / Caderneta',exact:true}).waitFor();
      await navigation.getByRole('button',{name:'Fixar favorito: Fiado / Caderneta',exact:true}).click();
      await search.fill('');
      await navigation.getByRole('button',{name:'Remover favorito: Fiado / Caderneta',exact:true}).first().waitFor();
      await navigation.getByRole('button',{name:'Remover favorito: Fiado / Caderneta',exact:true}).first().click();
      await navigation.getByRole('button',{name:'Recolher menu',exact:true}).click();
      assert.equal(await identity.locator('.mn-store-avatar').isVisible(),true,'Store identity remains in collapsed navigation');
      assert.equal(await identity.locator('.mn-store-name').isVisible(),false);
      await navigation.getByRole('button',{name:'Expandir menu',exact:true}).click();
      assert.equal(await identity.locator('.mn-store-name').isVisible(),true);
      const prompt=page.getByRole('region',{name:'Preparar o Pitacco para operar'});
      await prompt.getByRole('button',{name:'Iniciar configuração'}).click();
      const wizard=page.getByRole('region',{name:'Assistente de configuração inicial'});
      await wizard.getByRole('heading',{name:'Prepare sua loja para operar'}).waitFor();
      await wizard.getByRole('button',{name:'Executar verificação'}).click();
      await wizard.getByText('Verificação registrada.',{exact:false}).waitFor();
      assert.equal(launchRuns.length,1);
      await wizard.getByRole('button',{name:'Ver histórico de verificações'}).click();
      await wizard.getByText('Configuração básica válida').waitFor();
      assert.equal(await wizard.getByText('Teste presencial pendente').count(),3);
      await wizard.getByLabel('Telefone').fill('21988888888');
      await wizard.getByRole('button',{name:'Salvar dados básicos'}).click();
      await wizard.getByText('Dados da loja salvos.',{exact:false}).waitFor();
      await wizard.getByRole('button',{name:/Produtos do cardápio/}).click();
      await wizard.getByRole('button',{name:'Abrir Produtos'}).click();
      await page.getByRole('heading',{name:'Produtos',exact:true}).waitFor();
      await page.locator('.storefront-share').waitFor({state:'detached'});
      await navigation.getByRole('button',{name:'Visão Geral',exact:true}).click();
      await page.getByRole('heading',{name:'Visão Geral',exact:true}).waitFor();
      await merchantNavigate('Configurações','Aplicativos e downloads');
      await page.getByText('Versão 0.12.51',{exact:false}).waitFor();
      assert.match(await page.getByText('Versão 0.12.51',{exact:false}).textContent(),/17\/11\/2026.*13:00.*Brasília/);
      await page.getByRole('button',{name:'Baixar Pitacco Windows'}).waitFor();
      if(width===1440) await page.screenshot({path:'artifacts/menu-help-guide-printing.png'});
      assert.equal(await page.getByRole('link',{name:'Abrir Pitacco Entregador'}).getAttribute('href'),'https://entregador.pitacco.com.br/');
      assert.equal(await page.getByRole('button',{name:'Baixar Pitacco Windows'}).count(),1);
    }
    if(width<=800){
      await merchantNavigate('Configurações','Aplicativos e downloads');
      const apk=page.getByRole('link',{name:'Baixar Pitacco Pedidos',exact:true});
      await apk.waitFor();
      assert.equal(await apk.getAttribute('download'),'Pitacco-Pedidos-1.0.0.apk');
      assert.match(await page.getByText('Versão 1.0.0',{exact:false}).textContent(),/03\/12\/2026.*16:53.*Brasília/);
      assert.equal(await page.getByRole('link',{name:'Página de download',exact:true}).getAttribute('href'),'https://pitacco.com.br/baixar-pedidos/');
      const ordersCard=apk.locator('xpath=ancestor::section');
      await ordersCard.getByRole('button',{name:'Compartilhar download',exact:true}).waitFor();
      assert.equal(await ordersCard.getByRole('link',{name:'Página de download',exact:true}).count(),1);
      assert.equal(await page.getByRole('button',{name:'Compartilhar download',exact:true}).count(),1);
      assert.equal(await page.getByText('Verificar integridade do arquivo',{exact:true}).count(),0);
      assert.equal(await page.locator('.release-modern .release-integrity').count(),0);
      const primary=await apk.evaluate(el=>{const style=getComputedStyle(el),win=getComputedStyle(document.querySelector('.release-modern button.release-primary'));return {background:style.backgroundColor,windows:win.backgroundColor,height:el.getBoundingClientRect().height,decoration:style.textDecorationLine}});
      assert.ok(primary.height>=44&&primary.background===primary.windows&&primary.decoration==='none',JSON.stringify(primary));
      await apk.scrollIntoViewIfNeeded();
      const geometry=await apk.evaluate(el=>{
        const bar=document.querySelector('.mn-mobile-bar'), main=el.closest('main');
        // Center the APK action now that the share controls follow it.
        el.scrollIntoView({block:'center',inline:'nearest',behavior:'instant'});
        const r=el.getBoundingClientRect(),n=bar.getBoundingClientRect();
        const hit=document.elementFromPoint(r.left+r.width/2,r.top+r.height/2);
        return {top:r.top,bottom:r.bottom,barTop:n.top,clickable:hit===el||el.contains(hit),padding:parseFloat(getComputedStyle(main).paddingBottom)};
      });
      assert.ok(geometry.padding>=100&&geometry.top>=0&&geometry.bottom<=geometry.barTop-2&&geometry.clickable,'APK download must be fully visible above fixed mobile navigation: '+JSON.stringify(geometry));
      if(!(await navigation.isVisible()))await page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true}).click();
    }
    await navigation.getByRole('button', { name:'Visão Geral', exact:true }).click();
    await page.getByRole('heading', { name:'Visão Geral', exact:true }).waitFor();
    await page.locator('.storefront-share').waitFor({state:'attached'});
    assert.equal(await page.locator('.storefront-share').count(),1);
    const menuLink=page.locator('.storefront-share').getByRole('link',{name:'https://pitacco.com.br/loja-teste',exact:true});
    await menuLink.waitFor();
    assert.equal(await menuLink.getAttribute('href'),'https://pitacco.com.br/loja-teste');
    await page.locator('.storefront-share').getByRole('button',{name:'Copiar link'}).waitFor();
    try{
      await page.getByRole('region',{name:'Indicadores da loja'}).getByText('Ticket médio',{exact:true}).waitFor({timeout:8500});
    }catch(error){
      console.log(await page.locator('main').innerText());
      throw error;
    }
    assert.equal(await page.getByRole('region',{name:'Falha no painel'}).count(),0);
    if(width===768)await page.evaluate(()=>window.restoreFixtureUUID());
    await page.getByRole('group',{name:'Indicador do gráfico'}).getByRole('button',{name:'Pedidos'}).click();
    await page.getByRole('img',{name:'Gráfico de pedidos registrados'}).waitFor();
    await page.getByRole('combobox',{name:'Período da visão geral'}).selectOption('7');
    await page.getByRole('heading',{name:'Movimento por dia'}).waitFor();
    if (width <= 800) assert.equal(await navigation.isVisible(), false);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
    if (width <= 800) await page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true}).click();
    await merchantNavigate('Cardápio','Insumos e fichas técnicas');
    const inventory = page.getByRole('region', { name:'Controle de estoque' });
    await inventory.getByLabel('Nome').fill('Polpa de açaí');
    await inventory.getByLabel('Estoque mínimo').fill('100');
    await inventory.getByRole('button', { name:'Cadastrar insumo' }).click();
    await inventory.getByText('Estoque baixo', { exact:false }).waitFor();
    await inventory.getByRole('button', { name:'Movimentações', exact:true }).click();
    await inventory.getByLabel('Insumo').selectOption('fixture-ingredient');
    await inventory.getByLabel('Quantidade', { exact:true }).fill('250');
    await inventory.getByLabel('Motivo').fill('Compra de teste');
    await inventory.getByRole('button', { name:'Registrar movimentação' }).click();
    await inventory.getByText(/Compra de teste/).waitFor();
    await inventory.getByRole('button', { name:'Insumos', exact:true }).click();
    await inventory.getByText(/250 g/).waitFor();
    if (width <= 800) await page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true}).click();
    await merchantNavigate('Operação','Pedidos');
    const compactWindows=page.locator('.windows-link-card.compact');
    await compactWindows.getByRole('heading',{name:'Aplicativo Windows conectado'}).waitFor();
    assert.equal(await compactWindows.locator('.windows-last-print-check').count(),0);
    await compactWindows.getByText('Última atividade:',{exact:false}).waitFor();
    await compactWindows.getByRole('button',{name:'Atualizar conexão'}).click();
    await compactWindows.getByRole('heading',{name:'Aplicativo Windows conectado'}).waitFor();
    assert.equal(await compactWindows.getByRole('button').count(),2);
    if(width===375){
      await page.getByRole('article',{name:'Card do pedido D-180',exact:true}).waitFor();
      await page.getByRole('region',{name:'Central de pedidos',exact:true})
        .locator('.connection-bar').filter({hasText:'Conectado · sincronização ativa'}).waitFor();
    }else{
      const scheduledCard=page.getByRole('article',{name:'Card do pedido D-181',exact:true});
      assert.equal(await scheduledCard.locator('xpath=ancestor::section[@data-stage]').getAttribute('data-stage'),'analysis','Agendados aguardam aceite na coluna Em análise');
      await scheduledCard.locator('.pedidos-card-select').click();
      const scheduledDetails=page.getByRole('dialog',{name:'Pedido #D-181'});
      await scheduledDetails.getByText('Este pedido depende de aceite manual da loja e não entra no aceite automático.').waitFor();
      assert.equal(await scheduledDetails.getByRole('button',{name:'Aceitar pedido',exact:true}).isEnabled(),true,'A loja pode aceitar antes do horário de preparo');
      assert.equal(await scheduledDetails.getByRole('button',{name:'Aceitar e iniciar preparo',exact:true}).count(),0);
      await scheduledDetails.getByRole('button',{name:'Fechar detalhes do pedido'}).click();
    }
    const pendingCard=page.getByRole('article',{name:'Card do pedido D-180',exact:true});
    await pendingCard.locator('.pedidos-card-select').click();
    const pendingDetails=page.getByRole('dialog',{name:'Pedido #D-180'});
    const bounds=await pendingDetails.evaluate(dialog=>{
      const rect=dialog.getBoundingClientRect();
      const footer=dialog.querySelector('footer').getBoundingClientRect();
      const body=dialog.querySelector('.order-detail-body');
      return {inside:rect.top>=0&&rect.bottom<=innerHeight&&rect.left>=0&&rect.right<=innerWidth,
        bottom:Math.abs(rect.bottom-innerHeight)<2,centered:Math.abs((rect.left+rect.right)/2-innerWidth/2)<2,
        scroll:getComputedStyle(body).overflowY,footer:footer.top>=0&&footer.bottom<=innerHeight};
    });
    assert.ok(bounds.inside&&bounds.footer&&bounds.centered);
    assert.equal(bounds.scroll,'auto');
    assert.equal(bounds.bottom,width<=640);
    await page.keyboard.press('Escape');
    await pendingDetails.waitFor({state:'hidden'});
    assert.equal(await pendingCard.locator('.pedidos-card-select').evaluate(button=>button===document.activeElement),true);
    await pendingCard.locator('.pedidos-card-select').click();
    await pendingDetails.getByRole('button', { name:'Recusar pedido', exact:true }).click();
    await pendingDetails.getByLabel('Motivo da recusa').fill('Item indisponível');
    await pendingDetails.getByRole('button', { name:'Confirmar recusa', exact:true }).click();
    await pendingDetails.getByText('Recusados',{exact:true}).waitFor();
    await pendingDetails.getByRole('button',{name:'Fechar detalhes do pedido'}).click();
    await page.getByRole('button', { name:'Cancelados (1)', exact:true }).click();
    await page.locator('.pedidos-card').getByText('Cliente do pedido').waitFor();
    if(width===1440){
      await page.waitForURL(url=>url.searchParams.get('aba')==='Pedidos');
      await page.reload();
      const ordersRegion=page.getByRole('region',{name:'Central de pedidos',exact:true});
      await ordersRegion.waitFor();
      logisticsOrders=[flowOrder];
      const card=ordersRegion.getByRole('article',{name:'Card do pedido D-FLUXO',exact:true});
      const expectStage=label=>label==='Concluído'
        ?card.getByText(label,{exact:true}).waitFor({timeout:12000})
        :ordersRegion.locator('.pedidos-stage-column[data-stage="'+({'Em análise':'analysis','Em preparo':'preparing','Pronto':'ready','Em entrega':'delivery'}[label])+'"]').getByRole('article',{name:'Card do pedido D-FLUXO',exact:true}).waitFor({timeout:12000});
      await expectStage('Em análise');
      await card.getByRole('img',{name:'Plataforma Loja'}).waitFor();
      await card.getByText('1 × Açaí do fluxo',{exact:true}).waitFor();
      await card.locator('.pedidos-card-select').click();
      const details=page.getByRole('dialog',{name:'Pedido #D-FLUXO'});
      await details.getByText('Cliente do fluxo',{exact:true}).waitFor();
      assert.equal(await details.getByRole('link',{name:'(21) 99999-0000'}).getAttribute('href'),'tel:21999990000');
      assert.equal(new URL(await details.getByRole('link',{name:'Abrir rota'}).getAttribute('href')).searchParams.get('destination'),'Rua do Teste, 50');
      await details.getByText(/Complementos:.*Banana/).waitFor();
      await details.getByText(/Obs\.: Sem calda/).waitFor();
      await details.getByText('Cobrar na entrega',{exact:true}).waitFor();
      await details.getByText('Troco',{exact:true}).waitFor();
      await details.getByRole('button',{name:'Fechar detalhes do pedido'}).click();
      await card.getByRole('button',{name:'Aceitar',exact:true}).click();
      await expectStage('Em preparo');
      readyConfirmationEnabled=true;
      await card.getByRole('button',{name:'Marcar pronto',exact:true}).click();
      const readyDialog=page.getByRole('dialog',{name:'Tudo pronto?'});
      await readyDialog.getByText('1 item',{exact:true}).waitFor();
      await readyDialog.getByText('Açaí do fluxo',{exact:true}).waitFor();
      await readyDialog.getByRole('button',{name:'Ainda não',exact:true}).click();
      await readyDialog.waitFor({state:'hidden'});
      assert.equal(readyWrites,0,'Cancel must not mark the order ready');
      await expectStage('Em preparo');
      await card.getByRole('button',{name:'Marcar pronto',exact:true}).click();
      await readyDialog.getByRole('button',{name:'Sim, está pronto',exact:true}).click();
      await expectStage('Pronto');
      assert.equal(readyWrites,1,'Confirm must mark ready only once');
      await readyDialog.waitFor({state:'hidden'});
      readyConfirmationEnabled=false;
      await card.getByRole('button',{name:'Selecionar entregador',exact:true}).click();
      const dispatch=page.locator('dialog.dispatch-only');
      await dispatch.getByText('Rua do Teste, 50',{exact:true}).waitFor();
      await dispatch.getByText('GPS desatualizado — alocação manual disponível',{exact:true}).waitFor();
      assert.equal(await dispatch.getByRole('radio',{name:/Motoboy de teste/}).isDisabled(),false);
      await dispatch.getByRole('heading',{name:'Entregadores próprios',exact:true}).waitFor();
      await dispatch.getByText('Prioridade',{exact:true}).waitFor();
      // One selection commits a free courier and closes without a second click.
      await dispatch.getByRole('radio',{name:/Motoboy de teste/}).check();
      await dispatch.waitFor({state:'hidden'});
      await card.getByText('Entregador selecionado · aguardando saída').waitFor();
      await expectStage('Pronto');
      flowDelivery.status='retirada';
      await expectStage('Em entrega');
      assert.equal(await ordersRegion.getByRole('button',{name:'Concluídos (0)',exact:true}).count(),1);
      flowDelivery.status='entregue';
      await ordersRegion.getByRole('button',{name:'Concluídos (1)',exact:true}).click();
      await expectStage('Concluído');
      logisticsOrders=[];logisticsDeliveries=[];
      await card.waitFor({state:'hidden',timeout:12000});
      console.log('PASS merchant order flow, compact dispatch and restored Orders tab');
    }
    if(width===768){
      appointment.scheduled_release_at=new Date(Date.now()-1_000).toISOString();
      await page.locator('.pedidos-tabs').getByRole('button',{name:'Pedidos',exact:true}).click();
      const releasedCard=page.getByRole('article',{name:'Card do pedido D-181',exact:true});
      await releasedCard.getByRole('button',{name:'Aceitar',exact:true}).waitFor();
    }
    if (width <= 800) await page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true}).click();
    await merchantNavigate('Financeiro','Visão financeira');
    const financial = page.getByRole('region', {name:'Relatório financeiro'});
    await financial.getByRole('button', {name:'Gerar relatório'}).click();
    await financial.getByText('Vendas registradas', {exact:true}).waitFor();
      if(width===1440) await page.screenshot({path:'artifacts/menu-help-guide-profit.png'});
    await financial.getByText('Taxa de serviço recebida (10% opcional)',{exact:true}).waitFor();
    await financial.getByText('Estornos de comandas registrados no período',{exact:true}).waitFor();
    await financial.getByText('Recebimento líquido de comandas após estornos',{exact:true}).waitFor();
    assert.match(await financial.getByRole('row').filter({hasText:'Total bruto recebido de mesas e comandas'}).innerText(),/22,00/);
    assert.match(await financial.getByRole('row').filter({hasText:'Recebimento líquido de comandas após estornos'}).innerText(),/0,00/);
    await financial.getByText(/Não somar novamente aos totais/).waitFor();
    const csv = page.waitForEvent('download');
    await financial.getByRole('button', {name:'Baixar planilha CSV'}).click();
    const file = await csv;
    const financialCsv=await readFile(await file.path(),'utf8');
    assert.match(financialCsv,/"Vendas registradas";"Delivery próprio";"2";"73,00"/);
    assert.match(financialCsv,/"Total bruto recebido de mesas e comandas";"Mesas e comandas";"1";"22,00"/);
    assert.match(financialCsv,/"Estornos de comandas registrados no período";"Mesas e comandas";"1";"22,00"/);
    await page.evaluate(()=>{
      const open = window.open;
      window.open = (...argumentsList)=>{
        const preview = open.apply(window,argumentsList);
        preview.print = ()=>{preview.document.body.dataset.printed='true';};
        return preview;
      };
    });
    const popup = page.waitForEvent('popup');
    await financial.getByRole('button', {name:'Salvar como PDF'}).click();
    const preview = await popup;
    await preview.locator('body[data-printed="true"]').waitFor();
    await preview.getByText('Recebimentos confirmados no caixa', {exact:true}).waitFor();
    await preview.close();
    await page.getByRole('button',{name:'Resultado por pedido',exact:true}).click();
    const orderReport=page.getByRole('region',{name:'Resultado por pedido'});
    await orderReport.getByRole('button',{name:'Consultar pedidos'}).click();
    await orderReport.getByText('Aguardando custos',{exact:true}).waitFor();
    await orderReport.getByRole('button',{name:'Editar custos do pedido D-182'}).click();
    const costForm=orderReport.getByRole('form',{name:'Custos do pedido'});
    for(const [label,value] of [['Custo dos produtos','22'],['Taxa de pagamento adicional','3'],
      ['Custo de entrega adicional','8'],['Outros custos diretos','2'],['Desconto informado','5']]){
      await costForm.getByLabel(label,{exact:true}).fill(value);
    }
    await costForm.getByRole('button',{name:'Salvar custos'}).click();
    await orderReport.getByText('Custos salvos.',{exact:true}).waitFor();
    await orderReport.getByRole('cell',{name:/55,00/}).waitFor();
    await orderReport.getByRole('button',{name:'Perdas por cancelamento',exact:true}).click();
    await orderReport.getByRole('button',{name:'Consultar cancelamentos'}).click();
    await orderReport.getByRole('cell',{name:'C-079'}).waitFor();
    await orderReport.getByRole('button',{name:'Confirmar retorno de Refrigerante lacrado'}).click();
    const beverageReturn=orderReport.getByRole('form',{name:'Conferência de bebida retornada'});
    await beverageReturn.getByLabel('Confirmo que a bebida retornou fisicamente à loja').check();
    await beverageReturn.getByLabel('Confirmei que o lacre está intacto e o produto está apto à revenda').check();
    await beverageReturn.getByRole('button',{name:'Registrar entrada no estoque'}).click();
    await orderReport.getByText('Bebida recebida e saldo de estoque atualizado.').waitFor();
    await page.getByRole('button',{name:'Conciliação de repasses',exact:true}).click();
    const payouts=page.getByRole('region',{name:'Conciliação de repasses'});
    await payouts.getByLabel('Referência da conta').fill('loja-teste');
    await payouts.getByLabel('Referência do repasse').fill('repasse-teste');
    await payouts.getByLabel('Data do repasse').fill('2026-11-12');
    await payouts.getByLabel('Arquivo CSV').setInputFiles({
      name:'repasse.csv',mimeType:'text/csv',buffer:Buffer.from('pedido_externo;repasse_liquido\n001;22,50\n')
    });
    await payouts.getByRole('button',{name:'Importar repasse'}).click();
    await payouts.getByText('Repasse importado.').waitFor();
    await payouts.getByText('Divergente',{exact:true}).waitFor();
    if (width <= 800) await page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true}).click();
    await merchantNavigate('Configurações','Dados da loja');
    assert.equal(await page.locator('.storefront-share').count(),0,'O link global fica exclusivamente na Visão Geral');
    assert.equal(await page.locator('.store-settings-tabs').count(),0,'No repeated legacy settings toolbar');
    const registration=page.getByRole('region',{name:'Dados e identidade da loja'});
    await registration.getByLabel('WhatsApp para clientes').waitFor();
    await registration.getByLabel('Enviar ou alterar logotipo da loja').waitFor();
      if(width===1440) await page.screenshot({path:'artifacts/menu-help-guide-setup.png'});
    assert.equal(await registration.getByLabel('Enviar ou alterar logotipo da loja').isEnabled(),true,'O gestor altera a marca nos Dados da loja');
    assert.equal(await registration.getByLabel('WhatsApp para clientes').inputValue(),'21900000002');
    assert.equal(await registration.getByLabel('Telefone administrativo').inputValue(),'21900000001');
    if(width===1440){
      await page.evaluate(()=>{Object.defineProperty(navigator.geolocation,'getCurrentPosition',{configurable:true,value:success=>success({coords:{latitude:-22.7105,longitude:-43.4005,accuracy:136}})});});
      await registration.getByRole('button',{name:'Usar localização do celular ou computador'}).click();
      await registration.getByText(/precisão estimada de 136 m/).waitFor();
      const confirmPoint=registration.getByRole('button',{name:'Confirmar e salvar ponto da loja',exact:true});
      assert.equal(await confirmPoint.isEnabled(),true,'GPS can be explicitly confirmed without moving the marker');
      assert.equal(storePointWrites,0,'GPS must not implicitly persist coordinates');
      await confirmPoint.click();
      await registration.getByText(/Ponto exato da loja salvo/).waitFor();
      assert.equal(storePointWrites,1);
    }
    const registrationName=registration.getByLabel('Nome da loja',{exact:false});
    await registrationName.fill('Rascunho ainda não salvo');
    await page.evaluate(()=>window.dispatchEvent(new Event('pitacco:store-identity')));
    await page.locator('.store-identity-copy').getByText(store.name,{exact:true}).waitFor({state:'attached'});
    assert.equal(await registrationName.inputValue(),'Rascunho ainda não salvo','A sincronização não apaga a edição em andamento');
    await registrationName.fill(store.name);
    await registration.getByRole('radio',{name:'Pessoa Jurídica (CNPJ)'}).check();
    await registration.getByLabel('Razão social').waitFor();
    await registration.getByRole('radio',{name:'Pessoa Física (CPF)'}).check();
    const instagram=registration.getByLabel('Instagram (@ do perfil)',{exact:true});
    assert.equal(await instagram.inputValue(),'@loja.teste');
    assert.equal(await instagram.getAttribute('type'),'text');
    await instagram.fill('@novo.perfil');
    const postal=registration.getByLabel('CEP',{exact:false});
    await postal.fill('26070293');
    await registration.getByText('Endereço localizado. Confira os dados e informe o número.',{exact:true}).waitFor();
    assert.equal(await postal.inputValue(),'26070-293');
    const streetBox=await registration.getByLabel('Rua / avenida',{exact:false}).boundingBox(),cepBox=await postal.boundingBox();
    assert.ok(Math.abs(streetBox.height-cepBox.height)<=1,'Street and CEP have the same input height');
    assert.equal(await registration.getByLabel('Rua / avenida',{exact:false}).inputValue(),'Rua do CEP simulado');
    assert.equal(await registration.getByLabel('Bairro',{exact:false}).inputValue(),'Bairro simulado');
    assert.equal(await registration.getByLabel('Cidade',{exact:false}).inputValue(),'Nova Iguaçu');
    assert.equal(await registration.getByLabel('Estado',{exact:false}).inputValue(),'RJ');
    await registration.getByRole('button',{name:'Salvar dados da loja e liberar ponto',exact:true}).waitFor();
    assert.equal(await registration.getByRole('button',{name:'Salvar dados da loja e liberar ponto',exact:true}).isEnabled(),true);
    await registration.getByLabel('Rua / avenida',{exact:false}).fill('Rua corrigida pelo lojista');
    await postal.fill('00000000');
    await registration.getByText('CEP não encontrado. Preencha o endereço manualmente ou tente novamente.',{exact:true}).waitFor();
    assert.equal(await registration.getByLabel('Rua / avenida',{exact:false}).inputValue(),'Rua corrigida pelo lojista');
    if(width<=800){
      await merchantNavigate('Entregas','Área de entrega');
      const area=page.getByRole('region',{name:'Área de entrega',exact:true});
      await area.locator('form.delivery-zone-config').waitFor();
      if(width===768) await page.screenshot({path:'artifacts/menu-help-guide-delivery-area.png'});
      async function assertAreaWidth(){
        const geometry=await area.locator('form.delivery-zone-config').evaluate(form=>{
          const rect=form.getBoundingClientRect();
          const field=form.querySelector(':scope > fieldset').getBoundingClientRect();
          const map=form.querySelector('.delivery-zone-map').getBoundingClientRect();
          return {form:rect.width,field:field.width,map:map.width,display:getComputedStyle(form).display,overflow:form.scrollWidth>form.clientWidth+2};
        });
        assert.ok(Math.abs(geometry.field-geometry.form)<=2,'Delivery options occupy the full form width: '+JSON.stringify(geometry));
        assert.ok(Math.abs(geometry.map-geometry.form)<=2,'Map occupies the full form width: '+JSON.stringify(geometry));
        assert.equal(geometry.overflow,false,'Delivery form has no horizontal overflow');
      }
      await assertAreaWidth();
      await area.getByRole('radio',{name:'Polígonos por região'}).check();
      await assertAreaWidth();
      const zoneMap=area.locator('.delivery-zone-map');
      await zoneMap.locator('.leaflet-tile-loaded').first().waitFor();
      assert.equal(externalMapScriptRequests,0,'The editor loads its own bundled map runtime');
      await area.getByRole('button',{name:'Adicionar região'}).click();
      await zoneMap.scrollIntoViewIfNeeded();
      const size=await zoneMap.boundingBox();
      for(const [x,y] of [[.32,.34],[.68,.34],[.60,.68]]){
        await zoneMap.click({position:{x:Math.round(size.width*x),y:Math.round(size.height*y)}});
      }
      await area.getByText('3 de 30 pontos nesta região',{exact:true}).waitFor();
      assert.equal(await zoneMap.locator('.pitacco-polygon-handle').count(),3);
      await area.getByRole('button',{name:'Desfazer último ponto'}).click();
      await area.getByText('2 de 30 pontos nesta região',{exact:true}).waitFor();

      await merchantNavigate('Configurações','Dados da loja');
    }
    if(width===1440){
      assert.equal(await page.getByRole('region',{name:'Central de ajuda'}).count(),0);
      assert.equal(await page.getByRole('region',{name:'Chamados de suporte'}).count(),0);
      assert.equal(await page.getByRole('heading',{name:'Localização de saída'}).count(),0);
      await merchantNavigate('Entregas','Área de entrega');
      const codeSettings=page.getByRole('region',{name:'Configuração do código de confirmação de entrega'});
      await codeSettings.getByRole('combobox',{name:'Quantidade de dígitos do código da loja'}).selectOption('5');
      await codeSettings.getByRole('button',{name:'Salvar regra do código'}).click();
      await codeSettings.getByText('Quantidade de dígitos salva para os próximos pedidos da loja.').waitFor();
      await page.getByRole('slider',{name:/Raio de atendimento/}).press('ArrowLeft');
      for(let km=1;km<=4;km++){
        const region=page.locator('.delivery-region-editor').filter({has:page.getByText('Até '+km+' km',{exact:true})});
        if(km===1)await region.getByLabel('Frete (R$)',{exact:true}).fill('4.50');
        await region.getByLabel('Prazo mínimo (min)',{exact:true}).fill('30');
        await region.getByLabel('Prazo máximo (min)',{exact:true}).fill('50');
      }
      await page.getByRole('button',{name:'Salvar e ativar círculo de entrega'}).click();
      await page.getByText(/Taxas do círculo por quilômetro salvas/).waitFor();
      await merchantNavigate('Configurações','Formas de pagamento');
      assert.equal(await page.getByRole('region',{name:'Configuração do código de confirmação de entrega'}).count(),0);
      const publication=page.getByRole('region',{name:'Publicação e atendimento'});
      const paymentPanel=page.getByRole('region',{name:'Formas de pagamento',exact:true});
      await publication.getByRole('checkbox',{name:'Aceitar retirada'}).check();
      await publication.getByRole('button',{name:'Salvar publicação',exact:true}).click();
      await publication.getByText('Publicação salva.',{exact:true}).waitFor();
      if(width===768) await page.screenshot({path:'artifacts/menu-help-guide-publish.png'});
      await paymentPanel.getByRole('checkbox',{name:'Ticket — Balcão'}).check();
      await paymentPanel.getByRole('button',{name:'Salvar formas de pagamento',exact:true}).click();
      await paymentPanel.getByText('Formas de pagamento salvas.',{exact:true}).waitFor();
      const track=await paymentPanel.locator('.ps-track').first().boundingBox();
      assert.ok(track.width>track.height*1.5,'Payment selector is horizontal');
      const pricing=page.getByRole('region',{name:'Preços por forma de pagamento'});
      await pricing.getByRole('button',{name:'Preparar regras de preço'}).click();
      await pricing.getByRole('button',{name:/Balcão e PDV/}).click();
      await pricing.getByRole('button',{name:'Dinheiro',exact:true}).click();
      const adjustment=pricing.getByRole('group',{name:'Tipo de ajuste'});
      await adjustment.getByRole('button',{name:'Sem ajuste'}).waitFor();
      await adjustment.getByRole('button',{name:'Desconto'}).click();
      await pricing.getByLabel('Percentual (%)').fill('2.50');
      await pricing.getByText(/97,50/).waitFor();
      await adjustment.getByRole('button',{name:'Acréscimo'}).click();
      await pricing.getByLabel('Percentual (%)').fill('2.50');
      await pricing.getByText(/102,50/).waitFor();
      await pricing.getByRole('button',{name:'Salvar rascunho de preço'}).click();
      await pricing.getByText(/Rascunho salvo/).waitFor();
      assert.equal(await pricing.locator('[data-method^="voucher_"]').count(),0);
      assert.equal(await pricing.getByRole('button',{name:'Acréscimo',exact:true}).getAttribute('aria-pressed'),'true');
      assert.equal(await pricing.getByRole('button',{name:'Publicar regra de preço',exact:true}).count(),0);
      const pricingBox=await pricing.boundingBox();
      const typesBox=await adjustment.boundingBox();
      assert.ok(typesBox.x>=pricingBox.x-1&&typesBox.x+typesBox.width<=pricingBox.x+pricingBox.width+1,'Pricing adjustment controls remain inside their panel');
      const providers=page.getByRole('region',{name:'Integrações de pagamento'});
      await providers.getByRole('button',{name:/InfinitePay/}).click();
      const providerSettings=page.locator('dialog.modern-dialog');
      await providerSettings.getByRole('checkbox',{name:'Solicitar recebimento online'}).check();
      await providerSettings.getByText(/Preferência não ativa pagamentos/).waitFor();
      await providerSettings.getByRole('button',{name:'Salvar preferências de integração'}).click();
      await providerSettings.getByText('Preferência de integração salva. A ativação depende da homologação.').waitFor();
      await providerSettings.getByRole('button',{name:'Fechar janela',exact:true}).click();
      await providers.getByRole('button',{name:/InfinitePay.*Solicitado/}).waitFor();
      await merchantNavigate('Cardápio','Aparência do cardápio');
      const studio=page.getByRole('region',{name:'Estúdio de Cardápio Pitacco'});
      await studio.getByRole('heading',{name:'Estúdio de Cardápio'}).waitFor();
      assert.equal(await studio.getByLabel(/logotipo/i).count(),0,'A aparência não oferece upload de logotipo');
      // The preview is not a sidebar; its geometry must follow the actual
      // available workspace, including desktop-mode browsers on phones.
      const preview=studio.getByRole('complementary',{name:'Prévia do cardápio em tempo real'});
      for(const narrow of [false,true]){
        if(narrow)await page.setViewportSize({width:768,height:900});
        const layout=await preview.evaluate(node=>{
          const rect=node.getBoundingClientRect(),grid=node.parentElement.getBoundingClientRect();
          const device=node.querySelector('.design-preview-device').getBoundingClientRect();
          const buttons=[...node.querySelectorAll('.design-preview-steps button,.design-preview-switch button')].map(b=>b.getBoundingClientRect().height);
          return {tag:node.tagName,width:rect.width,gridWidth:grid.width,deviceWidth:device.width,buttons,gap:device.top-node.querySelector('.design-preview-steps').getBoundingClientRect().bottom};
        });
        assert.equal(layout.tag,'DIV','Preview must not inherit sidebar styles');
        if(layout.gridWidth<=740)assert.ok(layout.width>=layout.gridWidth-2,'Preview fills narrow workspace');
        assert.ok(layout.deviceWidth>=Math.min(390,layout.width-50),'Phone preview uses available width');
        assert.ok(layout.buttons.every(h=>h<=64),'Preview buttons have natural heights');
        assert.ok(layout.gap<=24,'No large blank space above preview');
      }
      await page.setViewportSize({width,height:900});
      assert.equal(await studio.getByRole('button',{name:/Urbano Blocos|Essencial Cabeçalho|Editorial Capa/}).count(),0,'Only V2 is offered');
      await studio.getByLabel('Cor Principal').fill('#b43e24');
      await studio.getByLabel('Cor Fundo do destaque',{exact:true}).fill('#7320c5');
      await studio.getByLabel('Cor Moldura',{exact:true}).fill('#edb600');
      await studio.getByLabel('Cor Botão Adicionar',{exact:true}).fill('#123456');
      await studio.getByRole('button',{name:'Restaurar cor Moldura',exact:true}).click();
      await studio.getByLabel('Slogan').fill('O melhor da cidade');
      await studio.getByRole('button',{name:'Computador'}).click();
      await studio.getByRole('button',{name:'Produto',exact:true}).click();
      const liveFrame=studio.locator('iframe[title="Prévia fiel do cardápio digital"]');
      await liveFrame.waitFor({state:'attached'});
      assert.match(await liveFrame.getAttribute('src'),/\/cardapio\/\?loja=loja-teste&pitacco_studio_preview=/);
      assert.equal(await studio.getByLabel('Slogan').inputValue(),'O melhor da cidade');
      assert.equal(await studio.locator('.design-live-menu').count(),0,'A prévia genérica foi removida');
      assert.equal(await studio.getByRole('button',{name:'Salvar rascunho'}).count(),0,'Botão antigo não deve aparecer');
      assert.equal(await studio.getByRole('button',{name:'Publicar alterações para os clientes'}).count(),0,'Não existe segunda publicação');
      page.once('dialog',dialog=>dialog.accept());
      await studio.getByRole('button',{name:'Salvar e publicar',exact:true}).click();
      await studio.getByRole('alert').filter({hasText:'Falha de conexão ao salvar e publicar'}).waitFor();
      assert.equal(await studio.getByLabel('Slogan').inputValue(),'O melhor da cidade','Erro não perde a edição');
      assert.equal(studioPublished,null,'Falha de conexão antes do commit não deve alterar o publicado');
      assert.equal(studioDraftVersion,0,'Falha não registra rascunho no servidor');
      page.once('dialog',dialog=>dialog.accept());
      await studio.getByRole('button',{name:'Salvar e publicar',exact:true}).click();
      await studio.getByText('Alterações salvas e publicadas!',{exact:false}).waitFor();
      assert.equal(studioDraftVersion,1);
      assert.equal(studioPublishedVersion,1);
      assert.equal(studioPublished.template,'pitacco-v2');
      assert.equal(studioPublished.primary,'#b43e24');
      assert.deepEqual(studioPublished.featured_colors,{background:'#7320c5',button:'#123456'});
      assert.equal(studioDraft.theme,studioPublished.theme,'Existing theme is preserved');
      assert.equal(studioDraft.primary,'#b43e24');
      assert.equal(await studio.getByRole('button',{name:'Salvar e publicar',exact:true}).isDisabled(),false,
        'O botão continua acessível sem novas alterações');
      await studio.getByRole('button',{name:'Salvar e publicar',exact:true}).click();
      await studio.getByText('A aparência já está publicada. Nenhuma alteração nova para publicar.',{exact:true}).waitFor();
      assert.equal(studioDraftVersion,1,'Sem mudanças não deve duplicar o rascunho');
      assert.equal(studioPublishedVersion,1,'Sem mudanças não deve criar versão publicada adicional');
      await studio.getByRole('button',{name:/Prévia e publicação/}).click();
      assert.equal(await studio.getByRole('button',{name:'Salvar rascunho'}).count(),0);
      await merchantNavigate('Configurações','Dados da loja');
      assert.equal(await page.getByRole('region',{name:'Estúdio de Cardápio Pitacco'}).count(),0);
      await merchantNavigate('Configurações','Horários de funcionamento');
      const hours=page.getByRole('region',{name:'Horário de funcionamento da loja'});
      await hours.getByRole('heading',{name:'Horário de funcionamento'}).waitFor();
      if(width===768) await page.screenshot({path:'artifacts/menu-help-guide-hours.png'});
      await hours.getByText('Horário inicial configurado para preservar suas vendas.').waitFor();
      await hours.getByRole('checkbox',{name:'Segunda-feira'}).uncheck();
      await hours.getByRole('button',{name:'Salvar horário de funcionamento'}).click();
      await hours.getByText(/Horários salvos!/).waitFor();
      assert.equal(storeHoursRows.some(x=>x.weekday===1),false,'Closed Monday must not have a window');
      await hours.getByRole('button',{name:'Pausar pedidos agora'}).click();
      await hours.getByRole('button',{name:'Reabrir conforme os horários'}).waitFor();
      assert.equal(storeHoursPaused,true);
      await hours.getByRole('button',{name:'Reabrir conforme os horários'}).click();
      await hours.getByRole('button',{name:'Pausar pedidos agora'}).waitFor();
      assert.equal(storeHoursPaused,false);
    }
    assert.equal(await page.getByRole('button',{name:'Agendamento',exact:true}).count(),0,'No duplicate merchant scheduling tab');
    await merchantNavigate('Configurações','Horários de funcionamento');
    const schedule = page.getByRole('region', {name:'Horário de funcionamento da loja'});
    await schedule.getByRole('switch',{name:'Aceitar pedidos agendados'}).check();
    if(width<=800){
      const save=schedule.getByRole('button',{name:'Salvar horário de funcionamento'});
      await save.scrollIntoViewIfNeeded();
      const button=await save.boundingBox(),bar=await page.locator('.mn-mobile-bar').boundingBox();
      assert.ok(button&&bar&&button.y+button.height<=bar.y,'Salvar permanece acima da navegação fixa do celular');
    }
    await schedule.getByRole('button',{name:'Salvar horário de funcionamento'}).click();
    await schedule.getByText('Horários salvos! O cardápio aceita agendamentos para os períodos configurados.').waitFor();
    assert.equal(storeAcceptsScheduled,true,'Agendamento edits the same published opening configuration');
    if(width===1440){
      await merchantNavigate('Configurações','Configurar impressão e visualizar nota');
      const manual=page.getByRole('region',{name:'Impressão manual no navegador'});
      await manual.getByRole('heading',{name:'Impressão manual no navegador'}).waitFor();
      if(width===1440) await page.screenshot({path:'artifacts/menu-help-guide-manual-print.png'});
      await manual.getByText(/O teste físico da impressora/).waitFor();
      const deliveryAlert=manual.getByRole('checkbox',{name:'Destacar entrega pela loja'});
      const setAlert=async enabled=>{
        const response=page.waitForResponse(r=>r.url().endsWith('/rest/v1/rpc/pitacco_set_store_delivery_print')&&r.ok());
        await deliveryAlert.click();
        await response;
        await manual.locator('input[type="checkbox"]:not(:disabled)'+(enabled?':checked':':not(:checked)')).waitFor();
        assert.equal(highlightStoreDelivery,enabled);
      };
      await setAlert(true);
      await setAlert(false);
      await setAlert(true);
      const windowsStatus=page.getByRole('region',{name:'Conexão do aplicativo Windows'});
      await windowsStatus.getByText('Pitacco Windows conectado e autenticado').waitFor();
      assert.equal(await page.getByRole('heading',{name:'Teste de impressão física'}).count(),0);
      assert.equal(await page.getByRole('heading',{name:'Impressoras por setor'}).count(),0);
      assert.equal(await page.getByTitle('Pré-visualização HTML da comanda').count(),0);
      await merchantNavigate('Entregas','Cadastro de motoboys');
      await page.locator('.courier-overview-grid').getByRole('button',{name:'Abrir acerto'}).waitFor();
      if(width===1440) await page.screenshot({path:'artifacts/menu-help-guide-couriers.png'});
      await page.getByRole('navigation',{name:'Seções de motoboys'})
        .getByRole('button',{name:'Entregas',exact:true}).click();
      const allocation=page.getByRole('region',{name:'Configuração de alocação automática'});
      await allocation.getByRole('heading',{name:'Alocação automática'}).waitFor();
      assert.equal(await page.getByRole('heading',{name:'Localização de saída'}).count(),0);
      assert.equal(await page.getByLabel('Latitude',{exact:true}).count(),0);
      assert.equal(await page.getByLabel('Longitude',{exact:true}).count(),0);
      await allocation.getByLabel('Modo de alocação').selectOption('automatico');
      await allocation.getByLabel('Máximo de pedidos por rota').fill('3');
      await allocation.getByRole('button',{name:'Salvar alocação'}).click();
      await page.getByText('Alteração salva.',{exact:true}).first().waitFor();
      await navigation.getByRole('button',{name:'Ajuda e suporte',exact:true}).click();
      const help=page.getByRole('region',{name:'Central de ajuda'});
      await help.getByRole('button',{name:'Como publicar o cardápio',exact:true}).waitFor();
      await help.locator('.hc-contact').getByRole('button',{name:'Abrir chamado',exact:true}).click();
      const support=page.getByRole('region',{name:'Chamados de suporte'});
      await support.getByRole('button',{name:'Enviar chamado'}).waitFor();
      await support.getByLabel('Assunto').fill('Configuração das entregas');
      await support.getByLabel('Tipo de problema').selectOption('entregas');
      await support.getByLabel('Descrição').fill('Preciso revisar as configurações da distribuição automática.');
      await support.getByRole('button',{name:'Enviar chamado'}).click();
      await support.getByText('Chamado criado.',{exact:false}).waitFor();
    }
    if (width <= 800) await page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true}).click();
    await merchantNavigate('Configurações','Usuários e permissões');
    const team=page.getByRole('region',{name:'Perfis de acesso individuais',exact:true});
    await team.getByRole('button',{name:'Novo acesso',exact:true}).click();
    const teamEditor=page.getByRole('dialog',{name:'Novo acesso',exact:true});
    await teamEditor.waitFor();
    assert.equal(await teamEditor.evaluate(el=>el.matches(':modal')),true);
    await teamEditor.getByRole('button',{name:/Acesso ao painel/}).click();
    await teamEditor.getByLabel('E-mail cadastrado',{exact:true}).fill('novo@example.com');
    await teamEditor.getByLabel('Tipo de acesso',{exact:true}).selectOption('lojista');
    assert.equal(await teamEditor.getByRole('button',{name:'Vincular acesso',exact:true}).isEnabled(),true);
    await teamEditor.getByRole('button',{name:'Cancelar',exact:true}).click();
    await teamEditor.waitFor({state:'detached'});
    assert.equal(await page.getByRole('heading',{name:'Autorizar acesso à loja',exact:true}).count(),0);
    assert.equal(await page.getByRole('heading',{name:'Acessos vinculados',exact:true}).count(),0);
    await merchantNavigate('Integrações','Central de integrações');
    if(width<=800&&!await navigation.isVisible())await page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true}).click();
    const integrationToggle=navigation.getByRole('button',{name:'Integrações',exact:true});
    if(await integrationToggle.getAttribute('aria-expanded')==='false')await integrationToggle.click();
    assert.equal(await navigation.getByRole('button',{name:'WhatsApp',exact:true}).count(),0);
    await merchantNavigate(null,'Enviar sugestão');
    const suggestions=page.getByRole('region',{name:'Enviar sugestão',exact:true});
    await suggestions.getByLabel('Tipo de sugestão').selectOption('integracao');
    await suggestions.getByLabel('Assunto').fill('Integração de testes');
    await suggestions.getByLabel('Descrição').fill('Gostaria de uma nova integração para facilitar a operação.');
    await suggestions.getByRole('button',{name:'Enviar sugestão',exact:true}).click();
    await suggestions.getByText('Sugestão enviada ao Super Admin.',{exact:false}).waitFor();
    await suggestions.getByText('Nova integração: Integração de testes',{exact:true}).waitFor();
    await merchantNavigate(null,'Ajuda e suporte');
    const helpCenter=page.getByRole('region',{name:'Central de ajuda',exact:true});
    await helpCenter.getByRole('button',{name:'Cardápio digital',exact:true}).waitFor();
    await page.screenshot({path:'artifacts/menu-help-home-'+width+'.png',fullPage:true});
    await helpCenter.getByRole('textbox',{name:'Buscar tutorial'}).fill('publicar cardapio');
    await helpCenter.getByRole('button',{name:'Como publicar o cardápio',exact:true}).click();
    const guide=helpCenter.getByRole('article',{name:'Como publicar o cardápio',exact:true});
    await guide.getByRole('heading',{name:'Cadastre os produtos'}).waitFor();
    assert.equal(await guide.locator('.hc-steps li').count(),4);
    assert.equal(await guide.getByRole('button',{name:'Ir para produtos',exact:true}).count(),1);
    await page.screenshot({path:'artifacts/menu-help-tutorial-'+width+'.png',fullPage:true});
    await guide.getByRole('button',{name:'Sim',exact:true}).click();
    await guide.getByText('Obrigado pela avaliação!').waitFor();
    await guide.getByRole('button',{name:'Ainda preciso de ajuda'}).click();
    const ticketForm=helpCenter.getByRole('region',{name:'Chamados de suporte'});
    await ticketForm.getByRole('button',{name:'Enviar chamado',exact:true}).waitFor();
    await ticketForm.getByLabel('Número do pedido (opcional)').waitFor();
    await ticketForm.getByLabel('Adicionar imagem',{exact:true}).waitFor();
    assert.equal(await ticketForm.getByRole('textbox',{name:'Assunto'}).evaluate(el=>el.scrollWidth<=el.clientWidth+2),true);
    const formBounds=await ticketForm.locator('form').evaluate(form=>[...form.querySelectorAll('label,button[type=submit]')].map(el=>({height:el.getBoundingClientRect().height,top:el.getBoundingClientRect().top,bottom:el.getBoundingClientRect().bottom})));
    assert.ok(formBounds.every((r,i)=>r.height<190&&(!i||r.top-formBounds[i-1].bottom<=40)),JSON.stringify(formBounds));
    assert.ok(formBounds.at(-1).height<=72,'support submit button stays compact');
    await page.screenshot({path:'artifacts/menu-help-form-'+width+'.png',fullPage:true});
    await ticketForm.getByLabel('Assunto',{exact:true}).fill('Pedido não localizado');
    await ticketForm.getByLabel('Descrição',{exact:true}).fill('Pedido não apareceu no painel.');
    await ticketForm.getByLabel('Número do pedido (opcional)').fill('12345');
    await ticketForm.getByLabel('Adicionar imagem',{exact:true}).setInputFiles({name:'evidencia.png',mimeType:'image/png',buffer:Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aC9kAAAAASUVORK5CYII=','base64')});
    await ticketForm.getByRole('button',{name:'Enviar chamado',exact:true}).click();
    await ticketForm.getByText('Chamado criado.',{exact:false}).waitFor();
    await ticketForm.getByRole('button',{name:'Acompanhar meus chamados'}).click();
    await helpCenter.getByText('Nova integração: Integração de testes',{exact:true}).waitFor();
    const createdTicket=helpCenter.locator('.hc-history-row').filter({has:page.getByText('Pedido não localizado',{exact:true})});
    await createdTicket.getByRole('button',{name:'Ver histórico e responder'}).click();
    await helpCenter.getByAltText('Imagem enviada no chamado',{exact:true}).waitFor();
    await page.screenshot({path:'artifacts/menu-help-history-'+width+'.png',fullPage:true});
    await merchantNavigate('Integrações','Central de integrações');
    const merchantHub=page.getByRole('region',{name:'Integrações da loja',exact:true});
    await merchantHub.waitFor();
    await merchantHub.getByRole('button',{name:/Cardápio digital/}).waitFor();
    const food99Card=merchantHub.locator('.mih-provider').filter({has:page.getByText('99Food',{exact:true})});
    await food99Card.getByText('Ativa',{exact:true}).waitFor();
    await food99Card.getByText('1 conta ativa · 2/3 cadastradas',{exact:true}).waitFor();
      if(width===1440) await page.screenshot({path:'artifacts/menu-help-guide-marketplaces.png'});
    assert.equal(await merchantHub.locator('.mih-provider').filter({has:page.getByText('Keeta',{exact:true})}).count(),0,'Keeta hidden even if registry and visibility contain it');
    await merchantHub.getByRole('searchbox',{name:'Buscar integração da loja'}).fill('Keeta');
    assert.equal(await merchantHub.locator('.mih-provider').count(),0);
    await merchantHub.getByRole('searchbox',{name:'Buscar integração da loja'}).fill('');

    assert.equal(await page.getByRole('navigation',{name:'Menu principal'}).getByRole('button',{name:'Entregas parceiras',exact:true}).count(),0);
    assert.equal(await merchantHub.getByRole('region',{name:'Recuperação de entregas'}).count(),0);
    await merchantHub.locator('.mih-provider').filter({has:page.getByText('iFood',{exact:true})}).click();
    const merchantIntegrationDialog=merchantHub.getByRole('dialog',{name:'Configurar iFood',exact:true});
    await merchantIntegrationDialog.waitFor();
    assert.equal(await merchantIntegrationDialog.evaluate(el=>el.matches(':modal')),true);
    await merchantIntegrationDialog.getByRole('button',{name:'Fechar',exact:true}).click();
    await merchantIntegrationDialog.waitFor({state:'detached'});
    await merchantHub.getByRole('button',{name:'Configurar entregas sob demanda'}).click();
    const recoveryDialog=merchantHub.getByRole('dialog',{name:'Configurar entregas sob demanda',exact:true});
    await recoveryDialog.getByRole('region',{name:'Recuperação de entregas'}).waitFor();
    assert.equal(await recoveryDialog.evaluate(el=>el.matches(':modal')),true);
    await recoveryDialog.getByRole('button',{name:'Fechar',exact:true}).click();
    await recoveryDialog.waitFor({state:'detached'});
    await merchantNavigate('Operação','Alertas');
    const alerts=page.getByRole('region',{name:'Central de alertas'});
    await alerts.getByText('Preparo acima do prazo',{exact:true}).waitFor();
    await alerts.getByRole('button',{name:'Atualizar alertas'}).click();
    await alerts.getByRole('button',{name:'Abrir pedidos'}).click();
    await page.locator('.pitacco-pedidos').first().waitFor({state:'visible'});
    if (width <= 800) await page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true}).click();
    await merchantNavigate('Configurações','Assinatura');
    const billing=page.getByRole('region',{name:'Situação da assinatura'});
    await billing.getByText('Vencida',{exact:true}).waitFor();
    await billing.getByRole('alert').filter({hasText:'Novos pedidos bloqueados'}).waitFor();
    assert.equal(await billing.getByRole('link',{name:'Regularizar assinatura'}).getAttribute('href'),'https://billing.example.invalid/');
    await billing.getByRole('button',{name:'Pix Automático',exact:true}).click();
    assert.equal(await billing.getByLabel(/CPF|CNPJ da empresa/).count(),0,'No fiscal document field in subscription checkout');
    await billing.getByRole('button',{name:'Gerar Pix Automático',exact:true}).click();
    await billing.getByLabel('Pix Copia e Cola').waitFor();
    assert.equal(await billing.getByLabel('Pix Copia e Cola').inputValue(),'fixture-pix-code');
    await billing.getByRole('button',{name:'Fechar',exact:true}).click();
    assert.equal(await billing.locator('.sub-workspace').count(),0);
    const billingGeometry=await billing.evaluate(el=>({width:el.clientWidth,scroll:el.scrollWidth}));
    assert.ok(billingGeometry.scroll<=billingGeometry.width+2,'Subscription fits the available width');
    assert.equal(await page.getByRole('button',{name:'Homologação',exact:true}).count(),0);
    await page.goto(adminPortal);
    async function adminLogin(password='senha-de-teste'){
      await page.getByLabel('Usuário',{exact:true}).fill(fixtureUsername);
      await page.getByLabel('Senha',{exact:true}).fill(password);
      await page.getByRole('button',{name:'Entrar',exact:true}).click();
    }
    await adminLogin('senha-incorreta');
    await page.getByRole('alert').filter({hasText:'Usuário ou senha inválidos.'}).waitFor();
    await adminLogin();
    await page.getByRole('alert').filter({hasText:'Não foi possível verificar sua autorização.'}).waitFor();
    assert.equal(await page.getByRole('navigation',{name:'Administração geral'}).count(),0);
    await page.getByRole('button',{name:'Sair',exact:true}).click();
    ownerMigrationApplied=true;
    await adminLogin();
    await page.getByRole('alert').filter({hasText:'Acesso exclusivo do proprietário'}).waitFor();
    await page.getByRole('button',{name:'Sair',exact:true}).click();
    adminMode=true;
    await adminLogin();
    const platform=page.getByRole('navigation',{name:'Administração geral'});
    async function adminNavigate(name){
      const toggle=page.getByRole('button',{name:'Menu administrativo'});
      if(await toggle.getAttribute('aria-expanded')==='false')await toggle.click();
      const label=({'Central de Aplicativos':'Aplicativos e versões','Plano Pitacco':'Planos e assinaturas','Assinaturas':'Planos e assinaturas','Homologação':'Integrações e homologações','Módulos do lojista':'Módulos e permissões'})[name]||name;
      await platform.getByRole('button',{name:label,exact:true}).click();
      if(name==='Plano Pitacco')await page.getByText('Catálogo e regras dos planos',{exact:true}).click();
      if(name==='Estabelecimentos'){await page.getByRole('button',{name:'Expandir '+store.name,exact:true}).click();await page.getByRole('button',{name:'Abrir '+store.name,exact:true}).click();}
    }
    const platformDashboard=page.getByRole('region',{name:'Visão geral do Pitacco'});
    await platformDashboard.getByText('Entregadores cadastrados',{exact:true}).waitFor();
    await platformDashboard.getByText('Pedidos em andamento',{exact:true}).waitFor();
    await platformDashboard.getByRole('rowheader',{name:store.name}).waitFor();
    assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),true);
    if(width===1440){
      await platformDashboard.getByRole('searchbox',{name:'Nome da loja'}).fill('Loja sem operação');
      await platformDashboard.getByRole('button',{name:'Buscar',exact:true}).click();
      await platformDashboard.getByText('Nenhuma loja encontrada.').waitFor();
      await platformDashboard.getByText('Lojas cadastradas',{exact:true}).waitFor();
      await platformDashboard.getByRole('searchbox',{name:'Nome da loja'}).fill('');
      await platformDashboard.getByRole('button',{name:'Buscar',exact:true}).click();
      await platformDashboard.getByRole('button',{name:'Abrir configuração de '+store.name}).click();
      await page.getByRole('region',{name:'Configuração do estabelecimento'}).waitFor();
      await page.getByRole('navigation',{name:'Seções do estabelecimento'}).getByLabel('Outras seções do estabelecimento').selectOption('Identidade');
      await page.getByLabel('WhatsApp para clientes').waitFor();
      assert.equal(await page.getByLabel('WhatsApp para clientes').inputValue(),'21900000002');
    }
    if(width===1440){
      await adminNavigate('Central de Aplicativos');
      await page.getByRole('heading',{name:'Nova versão',exact:true}).waitFor();
      await page.getByText('Nenhuma versão cadastrada.').waitFor();
      assert.equal(await page.getByLabel('Instalador',{exact:true}).getAttribute('accept'),'.exe,.msi');
      await page.getByLabel('Aplicativo',{exact:true}).selectOption('android');
      assert.equal(await page.getByLabel('Instalador',{exact:true}).getAttribute('accept'),'.apk');
    }
    const dark=page.getByRole('button',{name:'Ativar modo escuro'});
    await dark.click();
    assert.equal(await page.locator('.super-admin.pitacco-theme-dark').count(),1);
    await page.getByRole('button',{name:'Ativar modo claro'}).click();
    await adminNavigate('Plano Pitacco');
    const plan=page.getByRole('region',{name:'Planos comerciais'});
    await plan.getByRole('heading',{name:'Completo Flex',exact:true}).waitFor();
    await plan.getByRole('heading',{name:'Pitacco Livre',exact:true}).waitFor();
    assert.equal(await plan.getByRole('article').count(),2);
    await plan.getByText(/29,90.*mês/).waitFor();
    await plan.getByText('Comissão: 2%',{exact:true}).waitFor();
    await plan.getByText('Comissão: 0%',{exact:true}).waitFor();
    await adminNavigate('Financeiro do Pitacco');
    const finance=page.getByRole('region',{name:'Financeiro do Pitacco'});
    const daily=finance.getByRole('table',{name:'Valores por dia'});
    await daily.getByRole('cell',{name:/90,00/}).waitFor();
    await daily.getByRole('cell',{name:/59,90/}).waitFor();
    assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),true);
    if(width===1440){
      await finance.getByLabel('Loja',{exact:true}).selectOption(store.id);
      await finance.getByLabel('Período',{exact:true}).selectOption('today');
      await finance.getByRole('button',{name:'Consultar',exact:true}).click();
      await finance.getByRole('heading',{name:store.name,exact:true}).waitFor();
      const download=page.waitForEvent('download');
      await finance.getByRole('button',{name:'Baixar CSV'}).click();
      assert.match((await download).suggestedFilename(),/^pitacco-financeiro-.*\.csv$/);
    }
    await adminNavigate('Homologação');
    const integrationHub=page.getByRole('region',{name:'Central de integrações',exact:true});
    assert.equal(await integrationHub.locator('#hub-99food, #hub-general, #hub-ifood').count(),0,'Legacy tools are not rendered below the catalog');
    for(const provider of ['99Entrega','Uber Direct','Lalamove']){
      await integrationHub.locator('.ih-provider').filter({has:page.getByText(provider,{exact:true})}).click();
      const modal=page.getByRole('dialog',{name:'Configurar '+provider,exact:true});
      await modal.waitFor();
      assert.equal(await modal.evaluate(el=>el.matches(':modal')),true);
      await modal.getByRole('heading',{name:'Credenciais e conexão',exact:true}).waitFor();
      await modal.getByRole('button',{name:'Webhook',exact:true}).click();
      await modal.getByLabel('Endereço previsto',{exact:true}).waitFor();
      assert.match(await modal.getByLabel('Endereço previsto',{exact:true}).inputValue(),/^https:\/\/pitacco\.com\.br\/api\/integrations\/webhooks\//);
      await modal.getByRole('button',{name:'Testes',exact:true}).click();
      await modal.getByText('Orientações do fornecedor',{exact:true}).waitFor();
      await modal.getByRole('button',{name:'Liberação',exact:true}).click();
      await modal.getByRole('region',{name:'Liberação comercial'}).waitFor();
      await modal.getByRole('button',{name:'Fechar',exact:true}).click();
      await modal.waitFor({state:'detached'});
    }
    await integrationHub.locator('.ih-provider').filter({has:page.getByText('iFood Sob Demanda',{exact:true})}).click();
    const shippingModal=page.getByRole('dialog',{name:'Configurar iFood Sob Demanda',exact:true});
    await shippingModal.getByRole('button',{name:'Abrir homologação Shipping',exact:true}).click();
    assert.equal(await shippingModal.getByRole('button',{name:'Testes',exact:true}).getAttribute('aria-pressed'),'true');
    const shippingStore=shippingModal.getByRole('combobox',{name:/Loja de homologação Shipping/});
    await shippingStore.selectOption(store.id);
    assert.equal(await shippingStore.inputValue(),store.id);
    const shipping=shippingModal.getByRole('region',{name:'Homologação Shipping iFood',exact:true});
    await shipping.getByText('Contexto de teste encontrado',{exact:true}).waitFor();
    const stages=shipping.getByRole('navigation',{name:'Cenários oficiais Shipping',exact:true});
    assert.equal(await stages.getByRole('button').count(),5);
    const titles=['Polling de eventos','Pedido do iFood','Pedido externo','Alteração de endereço','Cancelamento'];
    for(const [index,title] of titles.entries()){
      const stage=stages.getByRole('button',{name:new RegExp(title)});
      await stage.click();
      await shipping.getByRole('heading',{name:title,exact:true}).waitFor();
      assert.equal(await stage.getAttribute('aria-current'),'step');
      await shipping.getByText('CENÁRIO '+(index+1)+' DE 5',{exact:true}).waitFor();
      if(index===2||index===4)assert.equal(await shipping.getByRole('button',{name:'Consultar cotação de entrega',exact:true}).isEnabled(),true);
    }
    assert.equal(await shippingModal.getByRole('region',{name:'Cinco etapas de homologação iFood',exact:true}).count(),0);
    assert.equal(shippingStatusReads,1,'Only the synthetic Shipping context was read; no provider writes');
    await shippingModal.getByRole('button',{name:'Fechar',exact:true}).click();
    await shippingModal.waitFor({state:'detached'});
    await integrationHub.locator('.ih-provider').filter({has:page.getByText('99Food',{exact:true})}).click();
    const food99Modal=page.getByRole('dialog',{name:'Configurar 99Food',exact:true});
    await food99Modal.getByRole('button',{name:'Testes',exact:true}).click();
    const food99=food99Modal.getByRole('region',{name:'Homologação 99Food',exact:true});
    await food99.getByRole('link',{name:'Abrir Portal de Desenvolvedores da 99Food'}).waitFor();
    await food99.getByLabel('Loja Pitacco para o teste',{exact:true}).selectOption(store.id);
    await food99.getByLabel('Etapa',{exact:true}).selectOption('99food_entrega_propria');
    await food99.getByLabel('Resultado do teste',{exact:true}).selectOption('approved');
    await food99.getByLabel('Evidência do teste',{exact:true}).fill('Pedido de teste atribuído a motoboy próprio');
    await food99.getByRole('button',{name:'Registrar teste',exact:true}).click();
    await food99.getByText('Teste da 99Food registrado.',{exact:true}).waitFor();
    await food99.getByText('Pedido de teste atribuído a motoboy próprio',{exact:true}).waitFor();
    assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),true);
    await food99Modal.getByRole('button',{name:'Fechar',exact:true}).click();
    await food99Modal.waitFor({state:'detached'});
    await integrationHub.locator('.ih-provider').filter({has:page.getByText('Asaas',{exact:true})}).click();
    const generalModal=page.getByRole('dialog',{name:'Configurar Asaas',exact:true});
    await generalModal.getByRole('button',{name:'Testes',exact:true}).click();
    const homologation=generalModal.getByRole('region',{name:'Homologação do Pitacco'});
    await homologation.getByLabel('Loja',{exact:true}).selectOption(store.id);
    await homologation.getByRole('button',{name:'Verificar configuração da loja'}).click();
    await homologation.getByRole('link',{name:'Abrir cardápio'}).waitFor();
    await homologation.getByLabel('ID da cobrança de teste').fill('pay_test');
    await homologation.getByRole('button',{name:'Consultar cobrança de teste'}).click();
    await homologation.getByText('Pagamento confirmado pelo Asaas.').waitFor();
    await homologation.getByText('Registro da confirmação no Pitacco pendente.').waitFor();
    await homologation.getByLabel('Observação').fill('Asaas conferido. Aguardando confirmação do webhook.');
    await homologation.getByRole('button',{name:'Salvar resultado'}).click();
    await homologation.getByText('Resultado registrado no histórico.').waitFor();
    await homologation.getByText('Asaas conferido. Aguardando confirmação do webhook.').waitFor();
    assert.equal(await generalModal.getByRole('region',{name:'Homologação de pagamentos',exact:true}).count(),0);
    await generalModal.getByRole('button',{name:'Fechar',exact:true}).click();
    await generalModal.waitFor({state:'detached'});
    for(const [provider,label,reference,cardName] of [
      ['pagbank','PagBank (PagSeguro)','ORDE_AAAAAAAA-BBBB','PagBank'],
      ['mercado_pago','Mercado Pago','123','Mercado Pago']
    ]){
      await integrationHub.locator('.ih-provider').filter({has:page.getByText(cardName,{exact:true})}).click();
      const payModal=page.getByRole('dialog',{name:'Configurar '+cardName,exact:true});
      await payModal.getByRole('button',{name:'Testes',exact:true}).click();
      const homologation=payModal.getByRole('region',{name:'Homologação do Pitacco'});
      await homologation.getByLabel('Loja',{exact:true}).selectOption(store.id);
      assert.equal(await homologation.getByLabel('ID da cobrança de teste').count(),0);
      const payments=homologation.getByRole('region',{name:'Homologação de pagamentos',exact:true});
      await payments.getByRole('button',{name:label,exact:true}).click();
      const form=payments.locator('form');
      await form.locator('[name=token]').fill('sandbox-fixture-'+provider);
      await form.locator('[name=reference]').fill(reference);
      await form.getByLabel('Valor esperado em reais').fill('12.50');
      await form.getByRole('button',{name:'Consultar pagamento',exact:true}).click();
      await form.getByText(/Pagamento confirmado pelo provedor/).waitFor();
      assert.equal(await form.locator('[name=token]').inputValue(),'');
      await form.getByRole('button',{name:'Usar resultado no registro',exact:true}).click();
      assert.ok((await homologation.getByLabel('Observação').inputValue()).includes(reference));
      await homologation.getByRole('button',{name:'Salvar resultado',exact:true}).click();
      await homologation.getByText('Resultado registrado no histórico.',{exact:true}).waitFor();
      await homologation.getByText('Consulta de teste · '+reference,{exact:false}).waitFor();
      await payModal.getByRole('button',{name:'Fechar',exact:true}).click();
      await payModal.waitFor({state:'detached'});
    }
    await adminNavigate('Estabelecimentos');
    const storeTabs=page.getByRole('navigation',{name:'Seções do estabelecimento'});
    await storeTabs.getByLabel('Outras seções do estabelecimento').selectOption('Catálogo');
    const productCatalog=page.getByRole('region',{name:'Catálogo do estabelecimento'});
    await productCatalog.getByRole('button',{name:'Novo produto',exact:true}).click();
    const editor=productCatalog.getByRole('form',{name:'Editar produto'});
    await editor.getByLabel('Nome do produto').fill('Açaí 500 ml');
    await editor.getByLabel('Categoria').fill('Açaí');
    await editor.getByLabel('Preço',{exact:true}).fill('16.50');
    assert.equal(await editor.getByRole('checkbox',{name:/Bebida industrializada e lacrada/}).isChecked(),false,
      'Alimentos nunca são classificados automaticamente como bebida retornável');
    await editor.getByRole('checkbox',{name:'Publicar no cardápio'}).check();
    await editor.getByRole('button',{name:'Salvar produto'}).click();
    await productCatalog.getByText('Produto salvo.').waitFor();
    await productCatalog.getByRole('button',{name:'Editar Açaí 500 ml'}).waitFor();
    await storeTabs.getByLabel('Outras seções do estabelecimento').selectOption('Checkout');
    const checkout=page.getByRole('region',{name:'Checkout do estabelecimento'});
    await checkout.getByLabel('Taxa de entrega').fill('7.50');
    await checkout.getByRole('button',{name:'Salvar checkout',exact:true}).click();
    await checkout.getByText('Configuração do checkout salva.').waitFor();
    await checkout.getByLabel('Tempo de preparo em minutos').fill('45');
    await checkout.getByRole('button',{name:'Salvar tempo de preparo',exact:true}).click();
    await checkout.getByText('Tempo de preparo salvo.').waitFor();
    await storeTabs.getByLabel('Outras seções do estabelecimento').selectOption('Agendamento');
    const adminSchedule=page.getByRole('region',{name:'Horário de funcionamento da loja'});
    await adminSchedule.getByRole('switch',{name:'Aceitar pedidos agendados'}).uncheck();
    await adminSchedule.getByRole('button',{name:'Salvar horário de funcionamento',exact:true}).click();
    await adminSchedule.getByText('Horários salvos! Pedidos imediatos somente nos intervalos definidos.').waitFor();
    assert.equal(storeAcceptsScheduled,false,'Super Admin edits the same scheduling switch');
    await adminNavigate('Módulos do lojista');
    const modules=page.getByRole('region',{name:'Módulos do painel do lojista'});
    await modules.getByLabel('Aplicar a').selectOption(store.id);
    await modules.getByLabel('Estoque',{exact:true}).selectOption('disabled');
    await modules.getByText('Estoque atualizado.').waitFor();
    adminMode=false;
    await page.goto(dashboard+'/app/');
    await page.getByRole('region',{name:'Indicadores da loja'}).waitFor();
    if(width<=800)await page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true}).click();
    await navigation.getByRole('button',{name:'Clientes',exact:true}).waitFor();
    await navigation.getByRole('button',{name:'Cardápio',exact:true}).waitFor();
    const catalogGroup=navigation.getByRole('button',{name:'Cardápio',exact:true});
    if(await catalogGroup.getAttribute('aria-expanded')==='false')await catalogGroup.click();
    assert.equal(await navigation.getByRole('button',{name:'Estoque e insumos',exact:true}).count(),0);
    assert.equal(await navigation.getByRole('button',{name:'Insumos e fichas técnicas',exact:true}).count(),0);
    assert.equal(await page.getByRole('button',{name:'Homologação',exact:true}).count(),0);

    // The complete merchant route must be tested, not only PizzaEditor in isolation.
    await page.goto(dashboard+'/app/?aba=Produtos');
    await page.getByRole('button',{name:'+ Nova pizza',exact:true}).click();
    const pizzaPage=page.getByRole('region',{name:'Cadastro de pizza'});
    await pizzaPage.waitFor();
    const productFields=pizzaPage.getByRole('region',{name:'Dados da pizza'});
    await productFields.getByLabel('Nome da pizza').fill('Pizza Teste');
    await productFields.getByLabel('Categoria',{exact:true}).fill('Pizzas');
    await productFields.getByText('Foto e descrição da pizza',{exact:true}).click();
    await productFields.getByLabel('Foto da pizza (JPG, PNG, WebP)').setInputFiles({name:'pizza.png',mimeType:'image/png',buffer:Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+Xn2kAAAAASUVORK5CYII=','base64')});
    await pizzaPage.getByRole('button',{name:'Novo tamanho',exact:true}).click();
    await pizzaPage.getByLabel('Nome do tamanho',{exact:true}).fill('Grande');
    await pizzaPage.getByRole('button',{name:/Continuar/}).click();
    await pizzaPage.getByRole('button',{name:'Novo sabor',exact:true}).click();
    await pizzaPage.getByLabel('Nome',{exact:true}).fill('Muçarela');
    assert.equal(await pizzaPage.locator('input[type=file]').count(),0,'Flavor must not have a photo upload');
    await pizzaPage.getByRole('button',{name:'Novo sabor',exact:true}).click();
    await pizzaPage.getByLabel('Nome',{exact:true}).fill('Calabresa');
    await pizzaPage.getByRole('switch',{name:'Disponibilidade de Calabresa'}).uncheck();
    await pizzaPage.getByRole('switch',{name:'Disponibilidade de Calabresa'}).check();
    const pizzaGeometry=await pizzaPage.evaluate(el=>{
      const rect=node=>node.getBoundingClientRect();
      const main=el.querySelector('.pz-page-main'),scroll=el.querySelector('.pz-page-scroll'),footer=el.querySelector('.pz-page-footer'),preview=el.querySelector('.pz-page-preview');
      return {page:rect(el).width,main:rect(main).width,scroll:rect(scroll).width,footerBottom:rect(footer).bottom,viewport:innerHeight,previewVisible:getComputedStyle(preview).display!=='none',overflow:el.scrollWidth>el.clientWidth+2};
    });
    assert.equal(pizzaGeometry.overflow,false,'Full pizza editor fits viewport');
    if(width<=800){
      assert.ok(pizzaGeometry.main>=pizzaGeometry.scroll-22,'Pizza fields fill mobile width: '+JSON.stringify(pizzaGeometry));
      assert.ok(pizzaGeometry.footerBottom<=pizzaGeometry.viewport+1,'Mobile actions visible at bottom');
      assert.equal(pizzaGeometry.previewVisible,false);
      await pizzaPage.getByRole('button',{name:'Ver prévia',exact:true}).click();
      await pizzaPage.getByRole('img',{name:'Foto da pizza'}).waitFor();
      await pizzaPage.getByRole('button',{name:'Editar pizza',exact:true}).click();
    }else{
      assert.equal(pizzaGeometry.previewVisible,true);
      await pizzaPage.getByRole('img',{name:'Foto da pizza'}).waitFor();
    }
    await pizzaPage.getByRole('button',{name:/Continuar/}).click();
    await pizzaPage.getByRole('button',{name:'Nova opção',exact:true}).click();
    await pizzaPage.getByLabel('Nome',{exact:true}).fill('Catupiry');
    await pizzaPage.getByRole('button',{name:/Continuar/}).click();
    await pizzaPage.getByLabel('Preço Muçarela — Grande',{exact:true}).fill('40');
    await pizzaPage.getByLabel('Preço Calabresa — Grande',{exact:true}).fill('45');
    await pizzaPage.getByLabel('Preço Catupiry — Grande',{exact:true}).fill('8');
    await pizzaPage.getByRole('heading',{name:'Resumo da configuração'}).waitFor();
    await pizzaPage.getByRole('button',{name:'Salvar e publicar',exact:true}).waitFor();
    await pizzaPage.getByRole('button',{name:'✕ Fechar',exact:true}).click();
    await pizzaPage.waitFor({state:'detached'});
    console.log('PASS full merchant pizza wizard, photo per item, price fields and responsive geometry '+width+'px');
    await page.goto(dashboard+'/app/');
    await page.getByRole('region',{name:'Indicadores da loja'}).waitFor();
    if(width<=800)await page.getByRole('navigation',{name:'Atalhos do celular'}).getByRole('button',{name:'Mais',exact:true}).click();
    if(width===1440){
      await merchantNavigate('Cardápio','Produtos');
      await page.waitForURL(url=>url.searchParams.get('aba')==='Produtos');
      await page.reload();
      await page.getByRole('heading',{name:'Editor de cardápio',exact:true}).waitFor();
      if(width===1440) await page.screenshot({path:'artifacts/menu-help-guide-products.png'});
      await page.getByRole('button',{name:'Editar',exact:true}).click();
      const complements=page.getByRole('region',{name:'Grupos e complementos'});
      await complements.getByLabel('Nome do item',{exact:true}).fill('Banana');
      await complements.getByLabel('Preço adicional (R$)',{exact:true}).fill('2.50');
      await complements.getByRole('button',{name:'Adicionar item',exact:true}).click();
      await complements.getByText('Complemento salvo.',{exact:true}).waitFor();
      await complements.getByRole('button',{name:'Salvar item',exact:true}).waitFor();
      const banana=complements.getByRole('form',{name:'Editar item Banana'});
      await banana.getByLabel('Preço adicional (R$)',{exact:true}).fill('3.00');
      await banana.getByLabel('Disponível',{exact:true}).uncheck();
      await banana.getByRole('button',{name:'Salvar item',exact:true}).click();
      await complements.getByText('Complemento salvo.',{exact:true}).waitFor();
      await page.getByRole('button',{name:'Fechar',exact:true}).click();
      await merchantNavigate('Operação','Pedidos');
      await page.getByRole('combobox',{name:'Trocar estabelecimento'}).selectOption(readOnlyStore.id);
      await page.getByRole('alert').filter({hasText:'Não foi possível verificar o acesso à loja.'}).waitFor();
      await page.getByRole('button',{name:'Tentar novamente',exact:true}).click();
      const ordersRegion=page.getByRole('region',{name:'Central de pedidos',exact:true});
      await ordersRegion.getByText('Solicite acesso de gestor para operar pedidos e configurações.').waitFor();
      assert.equal(await ordersRegion.getByRole('button',{name:'Aceitar e iniciar preparo',exact:true}).count(),0);
      failFeatureCheck=true;
      await page.goto(dashboard+'/app/?aba=Produtos');
      await page.getByRole('alert').filter({hasText:'Não foi possível carregar as funções da loja.'}).waitFor();
      assert.ok(await navigation.getByRole('button',{name:'Visão Geral',exact:true}).isVisible());
      failFeatureCheck=false;
      await page.getByRole('button',{name:'Tentar novamente',exact:true}).click();
      await page.getByRole('heading',{name:'Editor de cardápio',exact:true}).waitFor();
      await merchantNavigate('Operação','Pedidos');
      const liveOrders=page.getByRole('region',{name:'Central de pedidos',exact:true});
      await liveOrders.locator('.connection-bar').filter({hasText:'Conectado · sincronização ativa'}).waitFor();
      await page.getByRole('button',{name:'Ativar som de pedidos',exact:true}).click();
      await page.getByText('Som de pedidos ativado nesta aba.').waitFor();
      const newOrder=number=>({id:'30000000-0000-0000-0000-0000000000'+number,store_id:store.id,
        source:'ifood',status:'pending',gross:39,fees:0,created_at:new Date().toISOString(),
        receipt:{display_number:'IF-'+number,customer:'Cliente iFood',items:[],ifood_received_at:new Date().toISOString()}});
      const logistics=[['99food','loja','LOJA-23'],['99food','marketplace','99-24'],['ifood','marketplace','IF-25'],['keeta','marketplace','KT-26']];
      logisticsOrders=logistics.map(([source,mode,number],i)=>({id:'30000000-0000-0000-0000-00000000006'+i,store_id:store.id,
        source,status:'accepted',preparation_status:'ready',gross:39,created_at:new Date().toISOString(),receipt:{display_number:number,customer:'Cliente',items:i===0?[{name:'Açaí de teste',quantity:2}]:[],logistics:mode,
          address:i===0?{street:'Rua de Teste',number:'23',neighborhood:'Centro'}:null}}));
      logisticsDeliveries=logisticsOrders.map((order,i)=>({id:'40000000-0000-0000-0000-00000000006'+i,store_id:store.id,
        order_id:order.id,source:order.source,logistics_provider:logistics[i][1],status:'pendente'}));
      const ownCard=liveOrders.getByRole('article',{name:'Card do pedido LOJA-23',exact:true});
      await ownCard.getByText('Entrega própria',{exact:true}).waitFor();
      await ownCard.getByRole('img',{name:'Plataforma 99Food'}).waitFor();
      await ownCard.getByText('2 × Açaí de teste',{exact:true}).waitFor();
      await ownCard.locator('.pedidos-card-select').click();
      const ownDetails=page.getByRole('dialog',{name:'Pedido #LOJA-23'});
      await ownDetails.getByText('Rua de Teste, 23 · Centro',{exact:true}).waitFor();
      await ownDetails.getByRole('button',{name:'Fechar detalhes do pedido'}).click();
      await page.evaluate(()=>{
        window.__browserComandas=[];
        window.__browserPrints=0;
        window.open=()=>({
          document:{open(){},write(html){window.__browserComandas.push(html)},close(){}},
          focus(){},setTimeout(callback){callback()},print(){window.__browserPrints++},close(){}
        });
      });
      await ownCard.getByRole('button',{name:'Imprimir no navegador pedido LOJA-23'}).click();
      await page.waitForFunction(()=>window.__browserPrints===1);
       const printEvidence=await page.evaluate(()=>({html:window.__browserComandas[0],count:window.__browserPrints}));
      assert.equal(printEvidence.count,1);
      assert.ok(printEvidence.html.includes('99Food Nº LOJA-23'));
      assert.ok(printEvidence.html.includes('PAGAMENTO A CONFERIR'));
       assert.ok(printEvidence.html.includes('ENTREGA PELA LOJA'));
      assert.ok(!printEvidence.html.includes('*** PAGO ONLINE ***'));
      await ownCard.getByRole('button',{name:'Selecionar entregador',exact:true}).click();
      const dispatch=page.locator('dialog.dispatch-only');
      await dispatch.getByRole('heading',{name:'Entregadores próprios',exact:true}).waitFor();
      await dispatch.getByText('Prioridade',{exact:true}).waitFor();
      await dispatch.getByText('Rua de Teste, 23 · Centro',{exact:true}).waitFor();
      await page.getByRole('dialog').getByRole('button',{name:'Fechar detalhes',exact:true}).click();
      for(const [number,provider] of [['99-24','99Food'],['IF-25','iFood'],['KT-26','Keeta']]){
        const card=liveOrders.getByRole('article',{name:'Card do pedido '+number,exact:true});
        await card.getByText('Entrega via '+provider,{exact:true}).waitFor();
        assert.equal(await card.getByRole('button',{name:'Selecionar entregador',exact:true}).count(),0);
      }
      await page.waitForFunction(()=>window.orderTones===4);
      logisticsDeliveries=[];logisticsOrders=[];
      ifoodOrder=newOrder('81');
      await liveOrders.locator('.pedidos-card').filter({hasText:'#IF-81'}).waitFor();
      await page.waitForFunction(()=>window.orderTones===6);
      assert.equal(await page.getByRole('button',{name:'Verificar atualização',exact:true}).count(),0,'Updater is native-only');
      windowsSwitchFixture=true;
      // Mock the native alert and printer-context commands while exercising store selection.
      await page.addInitScript(origin=>{
        if(location.origin!==origin)return;
        window.nativeNotices=[];
        window.nativeOrderSounds=0;
        window.activeStoreCommands=[];
        window.nativeUpdateChecks=0;
        window.activeNativeStore=null;
        window.prematureLocalQueueReads=0;
        window.localQueueReads=0;
        window.__TAURI__={core:{invoke:async (command,args)=>{
          if(command==='set_active_store'){
            await new Promise(resolve=>setTimeout(resolve,args.storeId===null?100:350));
            window.activeNativeStore=args.storeId;
            window.activeStoreCommands.push(args.storeId);
            return null;
          }
          if(command==='check_update'){window.nativeUpdateChecks++;return 'O Pitacco já está atualizado.';}
          if(command==='device_id')return 'fixture-device';
          if(command==='windows_alert_health')return args.storeId===window.activeNativeStore?'active':'inactive';
          if(command==='list_printers')return [];
          if(command==='list_jobs'){
            if(!window.activeNativeStore){window.prematureLocalQueueReads++;throw Error('Selecione uma loja autenticada.');}
            window.localQueueReads++;
            return [];
          }
          if(command==='get_autostart')return false;
          if(command==='announce_order_arrivals'){
             if(!window.nativeAnnouncedIds)window.nativeAnnouncedIds=new Set();
             const fresh=(args.orderIds||[]).filter(id=>!window.nativeAnnouncedIds.has(args.storeId+':'+id));
             fresh.forEach(id=>window.nativeAnnouncedIds.add(args.storeId+':'+id));
             window.nativeOrderSounds+=fresh.length;
             if(fresh.length)window.nativeNotices.push(fresh.length===1?'Você tem um novo pedido.':fresh.length+' novos pedidos na sua loja.');
           }
           if(command==='notify_new_order')window.nativeNotices.push(args.message);
          if(command==='play_order_alert'||command==='play_order_alert_combo')window.nativeOrderSounds++;
          return null;
        }}};
      },dashboard);
      await page.goto(dashboard+'/app/');
      const windowsStore=page.getByRole('combobox',{name:'Trocar estabelecimento',exact:true});
      await windowsStore.getByRole('option',{name:'Selecione a loja deste computador'}).waitFor({state:'attached'});
      assert.equal(await windowsStore.inputValue(),'');
      const updater=page.getByRole('region',{name:'Atualizações do Windows'});
      const installed=JSON.parse(await readFile(new URL('../web/package.json',import.meta.url),'utf8')).version;
      await updater.getByText('Versão instalada: Pitacco Windows v'+installed,{exact:true}).waitFor();
      await updater.getByRole('button',{name:'Verificar atualização',exact:true}).click();
      await updater.getByRole('status').filter({hasText:'O Pitacco já está atualizado.'}).waitFor();
      assert.equal(await page.evaluate(()=>window.nativeUpdateChecks),1);
      assert.equal(await page.getByRole('button',{name:'Verificar atualização',exact:true}).count(),1);
      console.log('PASS Windows updater in sidebar shows installed package version before store selection');
      await windowsStore.selectOption(store.id);
      const desktopOrders=page.getByRole('region',{name:'Central de pedidos',exact:true});
      await desktopOrders.locator('.pedidos-card').filter({hasText:'#IF-81'}).waitFor();
      assert.deepEqual(await page.evaluate(()=>window.nativeNotices),[]);
      ifoodOrder=newOrder('82');
      await desktopOrders.locator('.pedidos-card').filter({hasText:'#IF-82'}).waitFor();
      await page.waitForFunction(()=>window.nativeNotices.includes('Você tem um novo pedido.')&&window.nativeOrderSounds===1);
      assert.ok(windowsPings.length>=1,'Windows app must send authenticated presence heartbeat');
      assert.deepEqual(await page.evaluate(()=>window.nativeNotices),['Você tem um novo pedido.']);
      console.log('PASS iFood incoming order alert on web and Windows bridge');
      await windowsStore.selectOption(desktopSecondStore.id);
      await desktopOrders.locator('.pedidos-card').filter({hasText:'#SEG-93'}).waitFor();
      assert.equal(await desktopOrders.locator('.pedidos-card').filter({hasText:'#IF-82'}).count(),0,'No old-store orders in the new tenant');
      await page.waitForFunction(id=>window.activeNativeStore===id,desktopSecondStore.id);
      assert.equal(await page.evaluate(uid=>localStorage.getItem('pitacco.windows.store.'+uid),user.id),desktopSecondStore.id);
      await page.reload();
      await desktopOrders.locator('.pedidos-card').filter({hasText:'#SEG-93'}).waitFor();
      assert.equal(await windowsStore.inputValue(),desktopSecondStore.id,'Selected store survives application reopen');
      await windowsStore.selectOption(store.id);
      await desktopOrders.locator('.pedidos-card').filter({hasText:'#IF-82'}).waitFor();
      assert.equal(await desktopOrders.locator('.pedidos-card').filter({hasText:'#SEG-93'}).count(),0);
      await page.waitForFunction(id=>window.activeNativeStore===id,store.id);
      assert.deepEqual(await page.evaluate(()=>window.nativeNotices),[],'Store switch is not a new order');
      console.log('PASS Windows two-store switch, isolated order feed, persisted selection and native printer context');
      // The approved operational Windows sidebar is intentionally narrower than the web panel.
       const nativeMenu=page.getByRole('navigation',{name:'Menu principal'});
       await desktopOrders.getByRole('button',{name:'Novo Pedido',exact:true}).waitFor();
       assert.equal(await nativeMenu.getByRole('button',{name:'Novo Pedido',exact:true}).count(),0);
       await desktopOrders.getByRole('button',{name:'Novo Pedido',exact:true}).click();
       await page.getByRole('heading',{name:'Novo Pedido',exact:true}).last().waitFor();
       await merchantNavigate(null,'Pedidos');
       await desktopOrders.locator('.pedidos-card').filter({hasText:'#IF-82'}).waitFor();
       const pause=nativeMenu.getByRole('button',{name:'Pausar loja',exact:true});
       await pause.waitFor();
       await pause.click();
       await nativeMenu.getByRole('button',{name:'Retomar loja',exact:true}).waitFor();
       assert.equal(storeHoursPaused,true);
       await nativeMenu.getByRole('button',{name:'Retomar loja',exact:true}).click();
       await pause.waitFor();
       assert.equal(storeHoursPaused,false);
       const appearance=nativeMenu.getByRole('group',{name:'Modo de aparência'});
       const statusRow=page.getByRole('group',{name:'Estado operacional da loja'});
       await statusRow.waitFor();
       await statusRow.getByText('Conectado',{exact:true}).waitFor();
       await statusRow.getByText('Impressão manual',{exact:true}).waitFor();
       const sidebar=page.locator('#pitacco-store-navigation');
       await page.waitForFunction(()=>getComputedStyle(document.querySelector('#pitacco-store-navigation')).backgroundColor==='rgb(169, 75, 27)');
       await appearance.getByRole('button',{name:'Escuro',exact:true}).click();
       assert.equal(await appearance.getByRole('button',{name:'Escuro',exact:true}).getAttribute('aria-pressed'),'true');
       await page.waitForFunction(()=>getComputedStyle(document.querySelector('#pitacco-store-navigation')).backgroundColor==='rgb(48, 39, 35)');
       assert.equal(await page.locator('.windows-official-brand').count(),0,'Merchant UI must retain shop identity');

       await appearance.getByRole('button',{name:'Claro',exact:true}).click();
       assert.equal(await appearance.getByRole('button',{name:'Claro',exact:true}).getAttribute('aria-pressed'),'true');
       await merchantNavigate('Cardápio','Itens do cardápio');
       await page.locator('.catalog-product-panel').waitFor();
       await merchantNavigate('Cardápio','Itens pausados');
       await page.locator('.catalog-product-panel').getByRole('heading',{name:'Itens pausados',exact:true}).waitFor();
       for(const hidden of ['Entregas','Financeiro','Operação','Integrações']){
         assert.equal(await nativeMenu.getByRole('button',{name:hidden,exact:true}).count(),0);
       }
       await merchantNavigate(null,'Configurar impressão e visualizar nota');
       await page.getByRole('heading',{name:'Computador responsável pela impressão',exact:true}).waitFor();
      assert.equal(await page.getByRole('heading',{name:'Modelos HTML de impressão',exact:true}).count(),0);
      assert.equal(await page.getByRole('heading',{name:'Atenção à impressão',exact:true}).count(),0);
      await page.getByRole('heading',{name:'Impressoras por setor',exact:true}).waitFor();
      assert.equal(await page.locator('[aria-label="Seções de configuração"]').isVisible(),false);
      await page.getByRole('heading',{name:'Impressão da cozinha',exact:true}).waitFor();
       await merchantNavigate(null,'Alertas e sons');
      await page.getByRole('heading',{name:'Preferências do aplicativo',exact:true}).waitFor();
      await page.waitForFunction(()=>window.localQueueReads>0);
      assert.equal(await page.evaluate(()=>window.prematureLocalQueueReads),0,'Local queue must wait for native store activation');
      assert.equal(await page.getByText(/Fila local:.*Selecione uma loja autenticada/).count(),0);
      assert.equal(await page.getByRole('heading',{name:'Computador responsável pela impressão',exact:true}).count(),0);
      assert.equal(await page.getByRole('button',{name:'Verificar atualização',exact:true}).count(),1);
      assert.equal(await page.getByRole('button',{name:'Outras funções',exact:true}).count(),0);
      assert.equal(await page.locator('.mn-favorites').count(),0);
      assert.equal(await page.locator('.mn-new-order').count(),0);
      await page.waitForFunction(id=>window.activeNativeStore===id,store.id);
      console.log('PASS Windows dedicated menu workspaces without duplicated controls or interrupted native printer context');
    }
    if(width===375||width===768){
      // Verify the companion's responsive layout against the same tenant fixture.
      // Earlier scenarios deliberately reject the original fixture; seed a new active state for this test.
      pendingOrder.status='pending';pendingOrder.created_at=new Date().toISOString();
      await page.goto(dashboard+'/app/?pitacco_pedidos=1');
      const mobile=page.locator('.pitacco-mobile-orders');
      await mobile.getByRole('button',{name:'Configurações',exact:true}).waitFor();
      if(await mobile.getByRole('button',{name:'Entrar',exact:true}).isVisible()){
        await mobile.locator('input[name=email]').fill(user.email);
        await mobile.locator('input[name=password]').fill('senha-de-teste');
        await mobile.getByRole('button',{name:'Entrar',exact:true}).click();
      }
      const board=mobile.locator('.mobile-order-board');
      await board.waitFor();
      await board.locator('.pedidos-card').first().waitFor();
      const gear=mobile.getByRole('button',{name:'Configurações',exact:true});
      assert.equal(await mobile.locator('.orders-settings-dialog').isVisible(),false);
      assert.equal(await mobile.getByRole('button',{name:'Sair da conta',exact:true}).isVisible(),false);
      assert.equal(await board.locator('.pedidos-kpis').isVisible(),false);
      if(width===375)assert.equal(await board.locator('.pedidos-stage-empty').count(),0);
      const grid=board.locator('.mobile-order-grid');
      assert.equal(await board.locator('.mobile-active-overview').count(),0);
      if(width===768){
        async function assertTabletBoard(ids=['analysis','preparing','ready']){
          const geometry=await grid.evaluate(el=>{
            const bounds=el.getBoundingClientRect();
            const lanes=[...el.querySelectorAll(':scope > .pedidos-stage-column')];
            return {ids:lanes.map(lane=>lane.dataset.stage),rects:lanes.map(lane=>{const r=lane.getBoundingClientRect();return {x:r.left,y:r.top,right:r.right,height:r.height,overflow:getComputedStyle(lane).overflowY}}),left:bounds.left,right:bounds.right,scrollWidth:el.scrollWidth,clientWidth:el.clientWidth};
          });
          assert.deepEqual(geometry.ids,ids);
          assert.equal(new Set(geometry.rects.map(r=>Math.round(r.y))).size,1,'Four operational lanes must share a row');
          assert.equal(new Set(geometry.rects.map(r=>Math.round(r.height))).size,1,'Lanes fill the same height');
          assert.ok(geometry.rects.every((r,i)=>r.x>=geometry.left-1&&r.right<=geometry.right+1&&r.overflow==='auto'&&(i===0||r.x>geometry.rects[i-1].x)),'All four lanes fit without horizontal scrolling');
          assert.ok(geometry.scrollWidth<=geometry.clientWidth+2);
          assert.equal(await grid.locator('.pedidos-stage-title').count(),ids.length);
          assert.ok(await grid.locator('.pedidos-stage-title').evaluateAll(headers=>headers.every(h=>{
            const lane=h.parentElement,rect=h.getBoundingClientRect(),parent=lane.getBoundingClientRect();
            const style=getComputedStyle(lane);
            const innerWidth=lane.clientWidth-parseFloat(style.paddingLeft)-parseFloat(style.paddingRight);
            return rect.width>=innerWidth-2&&rect.right<=parent.right+1&&rect.left>=parent.left-1&&getComputedStyle(h).display==='flex';
          })),'Stage headers must span the lane rather than shrink to a colored badge');
          assert.equal(await grid.locator('.pedidos-card .store-stage').count(),0,'Stage label is already in the column header');
          assert.equal(await grid.locator('.mobile-stage-toggle').count(),0);
        }
        await assertTabletBoard();
        await board.getByRole('button',{name:/^Agendados \(/}).click();
        assert.deepEqual(await grid.locator(':scope > .pedidos-stage-column').evaluateAll(nodes=>nodes.map(el=>el.dataset.stage)),['scheduled']);
        await board.getByRole('button',{name:'Pedidos',exact:true}).click();
        await assertTabletBoard();
        await page.setViewportSize({width:540,height:900});
        await board.locator('.mobile-tablet-active').waitFor();
        await assertTabletBoard();
        await page.setViewportSize({width:1024,height:700});
        await grid.locator('[data-stage=delivery]').waitFor();
        await assertTabletBoard(['analysis','preparing','ready','delivery']);
        await page.setViewportSize({width,height:900});
        tabletFixtureAcceptance='automatic';
        await board.locator('.tablet-acceptance-mode[data-mode=automatic]').waitFor({timeout:15000});
        await assertTabletBoard(['preparing','ready','delivery']);
        await board.locator('.tablet-pending-banner').click();
        await grid.locator('[data-stage=analysis] .pedidos-card').first().waitFor();
        await board.getByRole('button',{name:'Pedidos',exact:true}).click();
        await assertTabletBoard(['preparing','ready','delivery']);
        tabletFixtureAcceptance='manual';
      }else{
        assert.deepEqual(await grid.evaluate(el=>{const s=getComputedStyle(el);return [s.display,s.flexDirection]}),['flex','column']);
        const stageIds=['analysis','preparing','ready','delivery','scheduled','completed','cancelled','returned'];
        const sections=grid.locator(':scope > .pedidos-stage-column');
        const actualStageIds=await sections.evaluateAll(nodes=>nodes.map(el=>el.dataset.stage));
        assert.deepEqual(actualStageIds.filter(id=>stageIds.includes(id)),stageIds);
        assert.equal(new Set(actualStageIds).size,actualStageIds.length);
        for(const id of stageIds){
          const section=grid.locator(':scope > .pedidos-stage-column[data-stage="'+id+'"]');
          await section.waitFor({state:'visible'});
          assert.equal(await section.evaluate(el=>getComputedStyle(el).display),'grid');
          assert.equal(await section.locator('.mobile-stage-toggle').getAttribute('aria-expanded'),'true');
        }
        const completedToggle=grid.locator('[data-stage="completed"] > .mobile-stage-toggle');
        const analysisToggle=grid.locator('[data-stage="analysis"] > .mobile-stage-toggle');
        await completedToggle.click();
        assert.equal(await completedToggle.getAttribute('aria-expanded'),'false');
        assert.equal(await analysisToggle.getAttribute('aria-expanded'),'true');
        await completedToggle.click();
      }
      assert.ok(await mobile.evaluate(el=>el.scrollWidth<=el.clientWidth+2),'Companion must not scroll horizontally');
      await gear.click();
      const dialog=mobile.getByRole('dialog',{name:'Configurações'});
      await dialog.waitFor();
      await dialog.getByRole('button',{name:'Sair da conta',exact:true}).waitFor();
      await dialog.getByRole('button',{name:'Fechar configurações'}).click();
      await dialog.waitFor({state:'hidden'});
      // A full document reload must restore the authenticated order workspace without a new login.
      await page.reload();
      await board.waitFor();
      await board.locator('.pedidos-card').first().waitFor();
      assert.equal(await mobile.locator('form.orders-mobile-login').count(),0,'Persisted session must survive a full reload');
      await board.getByRole('button',{name:'Novo Pedido',exact:true}).click();
      await mobile.getByRole('button',{name:'Voltar aos pedidos'}).waitFor();
      await mobile.getByRole('button',{name:'Voltar aos pedidos'}).click();
      await board.waitFor();
      console.log('PASS mobile orders-only grid and hidden gear settings at '+width+'px');
    }
    assert.deepEqual(errors, []);
    await page.close();
    console.log(`PASS dashboard authentication, navigation, inventory, pending order decisions and reports at ${width}px`);
  }
} finally {
  await browser.close();
}

// Exercise the pizza editor in an isolated browser fixture as part of the site gate.
await import("./pizza-workspace.browser.mjs");
