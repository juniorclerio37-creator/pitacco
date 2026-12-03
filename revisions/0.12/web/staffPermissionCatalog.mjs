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
        "id": "cash.view",
        "label": "Caixa / Balcão"
      },
      {
        "id": "cash.manage",
        "label": "Operar caixa e recebimentos"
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
      },
      {
        "id": "couriers.manage",
        "label": "Gerenciar entregadores"
      }
    ]
  },
  {
    "label": "Cardápio e clientes",
    "entries": [
      {
        "id": "catalog.view",
        "label": "Visualizar cardápio"
      },
      {
        "id": "catalog.manage",
        "label": "Editar produtos e cardápio"
      },
      {
        "id": "inventory.view",
        "label": "Visualizar estoque"
      },
      {
        "id": "inventory.manage",
        "label": "Gerenciar estoque"
      },
      {
        "id": "customers.view",
        "label": "Consultar clientes"
      },
      {
        "id": "customers.manage",
        "label": "Gerenciar clientes"
      },
      {
        "id": "loyalty.manage",
        "label": "Gerenciar Fideliza+"
      }
    ]
  },
  {
    "label": "Administração",
    "entries": [
      {
        "id": "finance.view",
        "label": "Financeiro e faturamento"
      },
      {
        "id": "finance.manage",
        "label": "Lançamentos e despesas"
      },
      {
        "id": "reports.view",
        "label": "Relatórios de vendas"
      },
      {
        "id": "store.settings",
        "label": "Configurações da loja"
      },
      {
        "id": "integrations.manage",
        "label": "Integrações"
      },
      {
        "id": "staff.manage",
        "label": "Gerenciar funcionários"
      }
    ]
  }
];
export const staffPermissions=staffPermissionGroups.flatMap(g=>g.entries);
export const staffDependencies={
  "orders.create": [
    "orders.view"
  ],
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
  "cash.manage": [
    "cash.view"
  ],
  "delivery.assign": [
    "delivery.view"
  ],
  "delivery.manage": [
    "delivery.view"
  ],
  "catalog.manage": [
    "catalog.view"
  ],
  "inventory.manage": [
    "inventory.view"
  ],
  "customers.manage": [
    "customers.view"
  ],
  "finance.manage": [
    "finance.view"
  ]
};
export const staffTemplates=[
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
    "label": "Atendimento",
    "permissions": [
      "orders.view",
      "orders.create",
      "orders.accept",
      "orders.prepare",
      "orders.reprint",
      "cash.view",
      "cash.manage"
    ]
  },
  {
    "id": "expedicao",
    "label": "Expedição",
    "permissions": [
      "orders.view",
      "orders.prepare",
      "delivery.view",
      "delivery.assign"
    ]
  },
  {
    "id": "financeiro",
    "label": "Financeiro",
    "permissions": [
      "finance.view",
      "finance.manage",
      "reports.view"
    ]
  },
  {
    "id": "personalizado",
    "label": "Personalizado",
    "permissions": []
  }
];
export function normalizeStaffPermissions(values){
 const allowed=new Set(staffPermissions.map(p=>p.id));const selected=new Set(values.filter(v=>allowed.has(v)));
 for(const id of [...selected])for(const required of staffDependencies[id]||[])selected.add(required);
 return [...selected].sort();
}
export function toggleStaffPermission(values,id,enabled){
 const selected=new Set(values);if(enabled)selected.add(id);else{selected.delete(id);for(const [child,required] of Object.entries(staffDependencies))if(required.includes(id))selected.delete(child);}
 return normalizeStaffPermissions([...selected]);
}
