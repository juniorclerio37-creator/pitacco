export function topStatus({connection,print,alerts,hours,hoursFault}){
 const conn=connection==='connected'?['connection','Conectado','good','Atividade recente do aplicativo Windows nesta loja']:connection==='offline'||connection==='not_detected'?['connection','Desconectado','bad','Nenhuma atividade recente do aplicativo Windows']:['connection','Conexão a verificar','warn','Conexão ainda não confirmada'];
 const shop=hoursFault||typeof hours?.current?.open!=='boolean'?['store','Loja a verificar','warn','Horário atual indisponível']:hours.paused?['store','Loja pausada','warn','Recebimento do cardápio digital pausado']:hours.current.open?['store','Loja aberta','good','Cardápio digital aberto']:['store','Loja fechada','warn','Fora do horário de funcionamento do cardápio digital'];
 let printer=['printer','Impressão a verificar','warn','Configuração ou fila indisponível'];
 if(print?.queue?.attention===true)printer=['printer','Impressão: atenção','bad','Há falhas recentes de envio ou resultados incertos sem recuperação confirmada na mesma fila. Consulte o histórico antes de reimprimir.'];
 else if(print?.enabled===false)printer=['printer','Impressão manual','warn','Impressão automática desativada'];
 else if(print?.enabled===true&&Array.isArray(print.sectors)&&Array.isArray(print.printers)&&print.queue?.attention===false){
  const enabled=print.sectors.filter(s=>s.enabled);
  printer=enabled.length&&enabled.every(s=>print.printers.includes(s.printer))?['printer','Impressão configurada','good','Filas configuradas no Windows, sem falha operacional recente detectada. O histórico é preservado; isso não confirma saída física de papel.']:['printer','Verificar impressora','warn','Setor ou fila de impressora ausente'];
 }
 const bell=alerts==='active'?['alerts','Alertas ativos','good','Monitor nativo respondeu recentemente; não confirma volume físico do computador']:alerts==='stale'||alerts==='inactive'?['alerts','Alertas: atenção','warn','Monitor nativo sem resposta recente']:['alerts','Alertas a verificar','warn','Estado do monitor ainda não confirmado'];
 return [conn,shop,printer,bell];
}
