// Public connector descriptors only. Never store secrets or infer live readiness here.
export const integrationGroups=['Marketplaces','Logística','Pagamentos','Comunicação','Infraestrutura'];
export const integrationCatalog=[
 {id:'ifood',name:'iFood',group:'Marketplaces',mark:'iFood',color:'#ea1d2c',description:'Pedidos, eventos e vínculo das lojas.',target:'hub-ifood',docs:'https://developer.ifood.com.br/pt-BR/',scope:'Order e Events',state:'existing'},
 {id:'99food',name:'99Food',group:'Marketplaces',mark:'99',color:'#d4a400',description:'Pedidos, cardápio e vínculo de restaurantes.',target:'hub-99food',docs:'https://developer-food.99app.com/pt-BR/home',scope:'Marketplace',state:'evidence'},
 {id:'keeta',name:'Keeta',group:'Marketplaces',mark:'K',color:'#a87900',description:'Pedidos e cardápio.',target:'hub-general',scope:'Marketplace',state:'planned'},
 {id:'ifood-shipping',name:'iFood Sob Demanda',group:'Logística',mark:'iFood',color:'#ea1d2c',description:'Cotação e contratação de entregadores.',target:'hub-ifood',docs:'https://developer.ifood.com.br/pt-BR/',scope:'Shipping',state:'evidence'},
 {id:'99entrega',name:'99Entrega',group:'Logística',mark:'99',color:'#d4a400',description:'Entregas sob demanda de pedidos próprios.',docs:'https://entrega-api.99app.com/doc/',scope:'OAuth 2.0 · client credentials',state:'planned'},
 {id:'uber-direct',name:'Uber Direct',group:'Logística',mark:'Uber',color:'#151515',description:'Cotação, despacho e rastreamento.',scope:'Entregas externas',state:'planned'},
 {id:'lalamove',name:'Lalamove',group:'Logística',mark:'Lala',color:'#ee7524',description:'Entregas e acompanhamento logístico.',scope:'Entregas externas',state:'planned'},
 {id:'pagbank',name:'PagBank',group:'Pagamentos',mark:'Pag',color:'#258355',description:'Pix e confirmação de pagamentos.',target:'hub-general',scope:'Homologação de pagamentos',state:'evidence'},
 {id:'mercado-pago',name:'Mercado Pago',group:'Pagamentos',mark:'MP',color:'#007da9',description:'Autorização e pagamentos online.',target:'hub-general',scope:'Homologação de pagamentos',state:'evidence'},
 {id:'asaas',name:'Asaas',group:'Pagamentos',mark:'A',color:'#2152bd',description:'Cobranças e assinaturas do Pitacco.',target:'hub-general',scope:'Homologação de cobranças',state:'evidence'},
 {id:'infinitepay',name:'InfinitePay',group:'Pagamentos',mark:'IP',color:'#34433d',description:'Consulta e evidência de pagamentos.',target:'hub-general',scope:'Homologação de pagamentos',state:'evidence'},
 {id:'firebase',name:'Firebase',group:'Infraestrutura',mark:'FCM',color:'#c66c13',description:'Notificações dos aplicativos.',scope:'Notificações push',state:'inspect'},
 {id:'google-maps',name:'Google Maps',group:'Infraestrutura',mark:'Maps',color:'#2870c5',description:'Mapas e geocodificação.',scope:'Geolocalização',state:'inspect'},
 {id:'geoapify',name:'Geoapify',group:'Infraestrutura',mark:'G',color:'#346f9c',description:'Geocodificação e rotas.',scope:'Geolocalização',state:'inspect'},
 {id:'whatsapp',name:'WhatsApp',group:'Comunicação',mark:'WA',color:'#18844e',description:'Mensagens e avisos autorizados.',target:'hub-general',scope:'Homologação de comunicação',state:'evidence'},
 {id:'sendpulse',name:'SendPulse',group:'Comunicação',mark:'SP',color:'#266bd1',description:'E-mails transacionais.',scope:'Comunicação',state:'inspect'},
 {id:'sms',name:'SMS',group:'Comunicação',mark:'SMS',color:'#6754a7',description:'Códigos e mensagens transacionais.',scope:'Comunicação',state:'planned'}
];
export function filterIntegrations(query='',group='Todos'){
 const normalize=s=>String(s).normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase().trim();
 const q=normalize(query);
 return integrationCatalog.filter(p=>(group==='Todos'||p.group===group)&&normalize([p.name,p.description,p.scope,p.group].join(' ')).includes(q));
}
export function integrationStatus(provider,ifoodLinking){
 if(provider.id==='ifood')return ifoodLinking===true?'Vínculos liberados':ifoodLinking===false?'Vínculos pausados':'Status não consultado';
 return {evidence:'Ferramentas de homologação',planned:'Conector a implementar',inspect:'Configuração a inventariar'}[provider.state]||'Status não consultado';
}
