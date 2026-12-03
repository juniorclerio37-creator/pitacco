// Staff capability names are stable across web, Windows, and Android.
// A saved proposal is NOT an authorization. Server enforcement is mandatory before activation.
export const staffPermissionGroups=[
  {
    "label": "Operação",
    "entries": [
      {
        "id": "orders.view",
        "label": "Visualizar pedidos"
      },
      {
        "id": "orders.waiter",
        "label": "Garçom · somente atendimento presencial"
      },
      {
        "id": "orders.create",
        "label": "Criar novos pedidos"
      },
      {
        "id": "orders.accept",
        "label": "Aceitar ou recusar pedidos"
      },
      {
        "id": "orders.prepare",
        "label": "Alterar etapas de preparo"
      },
      {
        "id": "orders.cancel",
        "label": "Cancelar pedidos"
      },
      {
        "id": "orders.history",
        "label": "Histórico de pedidos"
      },
      {
        "id": "orders.reprint",
        "label": "Emitir segunda via"
      },
      {
        "id": "cash.manage",
        "label": "Recebimentos pendentes"
      }
    ]
  },
  {
    "label": "Entregas",
    "entries": [
      {
        "id": "delivery.view",
        "label": "Visualizar entregas"
      },
      {
        "id": "delivery.assign",
        "label": "Alocar ou realocar entregador"
      },
      {
        "id": "delivery.manage",
        "label": "Gerenciar entregas e ocorrências"
      }
    ]
  }
];
export const staffPermissions=staffPermissionGroups.flatMap(g=>g.entries);
export const staffDependencies={
  "orders.accept": [
    "orders.view"
  ],
  "orders.prepare": [
    "orders.view"
  ],
  "orders.cancel": [
    "orders.view"
  ],
  "orders.history": [
    "orders.view"
  ],
  "orders.reprint": [
    "orders.view"
  ],
  "delivery.assign": [
    "delivery.view"
  ],
  "delivery.manage": [
    "delivery.view"
  ]
};
export const staffTemplates=[
  {id:"garcom",label:"Garçom",permissions:["orders.waiter"]},
  {
    "id": "somente-novo-pedido",
    "label": "Somente novo pedido",
    "permissions": [
      "orders.create"
    ]
  },
  {
    "id": "cozinha",
    "label": "Cozinha",
    "permissions": [
      "orders.view",
      "orders.prepare"
    ]
  },
  {
    "id": "atendimento",
    "label": "Operação completa",
    "permissions": [
      "orders.view",
      "orders.create",
      "orders.accept",
      "orders.prepare",
      "orders.cancel",
      "orders.history",
      "orders.reprint",
      "delivery.view",
      "delivery.assign",
      "delivery.manage",
      "cash.manage"
    ]
  },
  {
    "id": "expedicao",
    "label": "Expedição",
    "permissions": [
      "delivery.view",
      "delivery.assign",
      "delivery.manage"
    ]
  },
  {
    "id": "personalizado",
    "label": "Personalizado",
    "permissions": []
  }
];
export function normalizeStaffPermissions(values){
 const allowed=new Set(staffPermissions.map(p=>p.id));const selected=new Set(values.filter(v=>allowed.has(v)));if(selected.has("orders.waiter"))return ["orders.waiter"];
 for(const id of [...selected])for(const required of staffDependencies[id]||[])selected.add(required);
 return [...selected].sort();
}
export function toggleStaffPermission(values,id,enabled){
 const selected=new Set(values);if(enabled){if(id==="orders.waiter")return ["orders.waiter"];selected.delete("orders.waiter");selected.add(id)}else{selected.delete(id);for(const [child,required] of Object.entries(staffDependencies))if(required.includes(id))selected.delete(child);}
 return normalizeStaffPermissions([...selected]);
}

 // Explicit staging scope, not a promise of feature parity with the merchant UI.
 export const staffStagingScopes={
 'orders.waiter':'Somente Novo Pedido compartilhado: balcão. Mesas e comandas aguardam implantação.',
 'orders.view':'Pedidos em preparo e prontos; ações pendentes conforme autorização.',
 'orders.create':'Balcão em dinheiro com ou sem cliente, retirada em dinheiro no ato ou posterior, complementos comuns.',
 'orders.accept':'Aceite e recusa de pedidos próprios imediatos, sem fiado.',
 'orders.prepare':'Marcar como pronto pedido próprio elegível.',
 'orders.cancel':'Cancelamento de pedido próprio elegível, com motivo.',
 'orders.history':'Histórico resumido de 30 dias.',
 'orders.reprint':'Segunda via de pedido próprio na fila existente.',
 'cash.manage':'Confirmar dinheiro recebido na retirada presencial.',
 'delivery.view':'Entregas em andamento, sem dados pessoais.',
 'delivery.assign':'Alocar e realocar frota própria antes da coleta.',
 'delivery.manage':'Retirar entregador e retomar alocação automática.',
 };

export function isStaffOperationalPermissions(values){return Array.isArray(values)&&values.length>0&&values.length<=staffPermissions.length&&new Set(values).size===values.length&&(!values.includes('orders.waiter')||values.length===1)&&values.every(v=>staffPermissions.some(p=>p.id===v)&&(staffDependencies[v]||[]).every(d=>values.includes(d)));}
