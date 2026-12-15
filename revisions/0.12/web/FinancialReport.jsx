import MarketplaceAccountReport from './MarketplaceAccountReport.jsx';
import MarketplaceReconciliation from './MarketplaceReconciliation.jsx';
import OrderProfitReport from './OrderProfitReport.jsx';
import React, {useEffect, useRef, useState} from 'react';

const dateFormat = new Intl.DateTimeFormat('sv-SE', {timeZone:'America/Sao_Paulo'});
const money = new Intl.NumberFormat('pt-BR', {style:'currency',currency:'BRL'});
const decimal = new Intl.NumberFormat('pt-BR', {useGrouping:false,minimumFractionDigits:2,maximumFractionDigits:2});
const labels = {
  vendas: 'Vendas registradas',
  taxas: 'Taxas registradas',
  acrescimos_pagamento: 'Acréscimos por pagamento (incluídos nas vendas)',
  descontos_pagamento: 'Descontos por pagamento (já abatidos das vendas)',
  pedidos_pendentes: 'Pedidos aguardando aceite',
  recebimentos: 'Recebimentos confirmados no caixa',
  recebimentos_fiado: 'Recebimentos registrados na caderneta',
  fiado_a_receber: 'Fiado em aberto — saldo atual das vendas do período',
  fiado_reservado: 'Fiado reservado — pedidos do período ainda não entregues',
  despesas: 'Despesas lançadas',
  acertos_entregadores: 'Pagamentos registrados aos entregadores',
  local_consumo: 'Consumo das comandas recebidas',
  local_servico: 'Taxa de serviço recebida (10% opcional)',
  local_acrescimo: 'Acréscimos de pagamento das comandas',
  local_desconto: 'Descontos de pagamento das comandas',
  local_total: 'Total bruto recebido de mesas e comandas',
  local_estornos: 'Estornos de comandas registrados no período',
  local_liquido: 'Recebimento líquido de comandas após estornos'
};

function csvValue(value) {
  const text = String(value);
  const safe = /^[=+@\-\t\r]/.test(text) ? "'" + text : text;
  return '"' + safe.replaceAll('"','""') + '"';
}

export default function FinancialReport({client,store,initialView='report',navigationKey,sidebarOnly=false}) {
  const today = dateFormat.format(new Date());
  const [view,setView]=useState(initialView);
  useEffect(()=>setView(initialView),[initialView,navigationKey]);
  const [start,setStart] = useState(today.slice(0,8)+'01');
  const [end,setEnd] = useState(today);
  const [report,setReport] = useState(null);
  const [busy,setBusy] = useState(false);
  const [error,setError] = useState('');
  const table = useRef(null);

  async function load(event) {
    event.preventDefault();
    setBusy(true);
    setError('');
    setReport(null);
    try {
      const {data,error} = await client.rpc('pitacco_period_financial_report',{p_store:store.id,p_start:start,p_end:end});
      if (error) throw error;
      const rows = [...data].sort((a,b)=>
        Object.keys(labels).indexOf(a.metric)-Object.keys(labels).indexOf(b.metric)||
        String(a.channel||'').localeCompare(String(b.channel||''),'pt-BR'));
      const local = await client.rpc('pitacco_local_service_financial_breakdown',{p_store:store.id,p_start:start,p_end:end});
      // Older deployments do not have local service. Never fabricate zero
      // balances if the supplemental request is missing or fails.
      const localUnavailable=local.error?.code==='PGRST202'||local.error?.code==='42883';
      if(local.error&&!localUnavailable) throw local.error;
      if(!localUnavailable&&(!local.data||local.data.closed_count==null)) throw new Error('Detalhamento de comandas indisponível.');
      const d=local.data;
      const channel='Mesas e comandas';
      const localRows=localUnavailable?[]:[
        {metric:'local_consumo',channel,entries:d.closed_count,amount:d.base_amount},
        {metric:'local_servico',channel,entries:d.service_count,amount:d.service_amount},
        {metric:'local_acrescimo',channel,entries:d.increase_count,amount:d.payment_increase},
        {metric:'local_desconto',channel,entries:d.discount_count,amount:d.payment_discount},
        {metric:'local_total',channel,entries:d.closed_count,amount:d.received_amount},
        ...(d.refund_count==null?[]:[{metric:'local_estornos',channel,entries:d.refund_count,amount:d.refund_amount},{metric:'local_liquido',channel,entries:'',amount:d.net_received_amount}])
      ];
      setReport({start,end,rows:[...rows,...localRows],localUnavailable});
    } catch (failure) {
      setError(failure.message || 'Não foi possível gerar o relatório.');
    } finally {
      setBusy(false);
    }
  }

  function download() {
    setError('');
    const rows = [
      ['Início','Fim','Indicador','Canal','Registros','Valor (R$)'],
      ...report.rows.map(row=>[report.start,report.end,labels[row.metric]||row.metric,row.channel||'',row.entries,decimal.format(row.amount)]),
      [report.start,report.end,report.localUnavailable?'Detalhamento de comandas indisponível':'Recebimentos brutos de comandas já incluídos nos recebimentos gerais; estornos são saídas separadas; não somar novamente','', '', '']
    ];
    const file = new Blob(['\uFEFF',rows.map(row=>row.map(csvValue).join(';')).join('\r\n')], {type:'text/csv;charset=utf-8'});
    const url = URL.createObjectURL(file);
    const link = document.createElement('a');
    link.href=url;
    link.download=`pitacco-financeiro-${report.start}_${report.end}.csv`;
    link.click();
    setTimeout(()=>URL.revokeObjectURL(url),1000);
  }

  function print() {
    setError('');
    const preview = window.open('','_blank','popup,width=860,height=720');
    if (!preview) {
      setError('Permita a abertura da janela do relatório e tente novamente.');
      return;
    }
    preview.opener=null;
    const doc = preview.document;
    doc.title = 'Relatório financeiro Pitacco';
    const style = doc.createElement('style');
    style.textContent = 'body{font:14px system-ui;color:#29221d;margin:30px}h1{font-size:22px}table{border-collapse:collapse;width:100%}th,td{padding:9px;border-bottom:1px solid #ddd;text-align:left}tr{break-inside:avoid}th{border-top:2px solid #d45c26}';
    doc.head.append(style);
    const heading = doc.createElement('h1');
    heading.textContent = 'Relatório financeiro — ' + store.name;
    const note = doc.createElement('p');
    note.textContent = report.localUnavailable?'Detalhamento de comandas indisponível nesta versão do servidor.':'Mesas e comandas: recebimentos brutos já incluídos nos recebimentos gerais. Estornos registrados por data da devolução; o líquido se refere apenas a comandas. Não somar novamente aos totais.';
    const period = doc.createElement('p');
    period.textContent = `Período de ${report.start.split('-').reverse().join('/')} a ${report.end.split('-').reverse().join('/')}`;
    doc.body.append(heading,period,note,table.current.cloneNode(true));
    preview.focus();
    preview.print();
  }

  return <>
    {!sidebarOnly&&<div className="pitacco-local-tabs" role="group" aria-label="Tipos de relatório">
      <button type="button" className={view==='report'?'active':'secondary'} onClick={()=>setView('report')}>Resumo financeiro</button>
      <button type="button" className={view==='orders'?'active':'secondary'} onClick={()=>setView('orders')}>Resultado por pedido</button>
      <button type="button" className={view==='settlement'?'active':'secondary'} onClick={()=>setView('settlement')}>Conciliação de repasses</button>
    </div>}
    {view==='settlement'&&<MarketplaceReconciliation client={client} storeId={store.id}/>}
    {view==='orders'&&<OrderProfitReport client={client} storeId={store.id}/>}
    {view==='report'&&<section className="panel" aria-label="Relatório financeiro" aria-busy={busy}>
    <h3>Resumo financeiro por período</h3>
    <p>Vendas registradas não significam dinheiro recebido. Os pagamentos da caderneta aparecem separadamente dos recebimentos do caixa. Os saldos de fiado mostram a situação atual dos pedidos criados no período selecionado. Acréscimos e descontos por forma de pagamento são informativos: o valor das vendas já inclui esses ajustes.</p>
    <form onSubmit={load}>
      <label>Data inicial <input type="date" required value={start} max={end||undefined} onChange={event=>setStart(event.target.value)}/></label>
      <label>Data final <input type="date" required value={end} min={start||undefined} onChange={event=>setEnd(event.target.value)}/></label>
      <button disabled={busy}>{busy?'Gerando…':'Gerar relatório'}</button>
    </form>
    {error&&<p role="alert">{error}</p>}
    {report&&<>
      <MarketplaceAccountReport key={store.id+':'+report.start+':'+report.end} client={client} storeId={store.id} start={report.start} end={report.end}/>
      {report.localUnavailable?<p role="status">Detalhamento de comandas indisponível nesta versão do servidor.</p>:<p>Mesas e comandas: recebimentos brutos já incluídos nos recebimentos gerais. Estornos registrados por data da devolução; o líquido se refere apenas a comandas. Não somar novamente aos totais. A taxa de serviço não representa um repasse efetuado ao garçom.</p>}
      <div style={{overflowX:'auto'}}>
        <table ref={table}>
          <thead><tr><th>Indicador</th><th>Canal</th><th>Registros</th><th>Valor</th></tr></thead>
          <tbody>{report.rows.map(row=><tr key={row.metric+'|'+(row.channel||'')}>
            <td>{labels[row.metric]||row.metric}</td><td>{row.channel||'Todos'}</td><td>{row.entries}</td><td>{money.format(row.amount)}</td>
          </tr>)}</tbody>
        </table>
      </div>
      <div className="dispatch-actions">
        <button type="button" className="secondary" onClick={download}>Baixar planilha CSV</button>
        <button type="button" className="secondary" onClick={print}>Salvar como PDF</button>
      </div>
    </>}
  </section>}
  </>;
}
