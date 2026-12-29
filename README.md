# Sistema de Gestão Comercial em Oracle — Modelagem, PL/SQL e Relatórios

Projeto de portfólio que simula, de ponta a ponta, o núcleo de dados de um mini-ERP comercial rodando em **Oracle Database**: modelo relacional normalizado, regras de negócio implementadas em **PL/SQL** (package, procedures, functions, triggers e tratamento de exceções) e uma camada de **relatórios gerenciais em SQL** no estilo das consultas que alimentam ferramentas como **Oracle BI Publisher / OTBI**.

## Objetivo

Demonstrar na prática as competências de um consultor técnico Oracle / analista de dados:

- **Modelagem relacional** com integridade referencial completa (PK, FK, UNIQUE, CHECK), colunas `IDENTITY`, índices justificados e comentários de dicionário de dados (`COMMENT ON`).
- **PL/SQL profissional**: encapsulamento em `PACKAGE`, controle transacional, trava de linha (`SELECT ... FOR UPDATE`), cursores explícitos, `SYS_REFCURSOR` para integração com relatórios e exceções de negócio com `RAISE_APPLICATION_ERROR`.
- **SQL analítico Oracle**: `NVL`, `CASE`, `DECODE`, `TO_CHAR` com `NLS_DATE_LANGUAGE`, agregações e **funções analíticas** (`RANK() OVER`, `SUM() OVER`, `PARTITION BY`).

## Modelo de negócio

Uma distribuidora vende produtos de informática, escritório, eletrodomésticos, áudio/vídeo, rede e impressão para clientes PF e PJ. O fluxo de venda é:

```
ABERTO → FATURADO → PAGO → ENVIADO → ENTREGUE   (ou CANCELADO, com estorno de estoque)
```

Regras implementadas no banco (não na aplicação):

- Cliente inativo não abre pedido; produto inativo não é vendido.
- Nenhuma venda pode baixar o estoque abaixo de zero — validado na procedure, por `CHECK` e por trigger (defesa em profundidade).
- O preço do item é **congelado no momento da venda** (snapshot), para que reajustes futuros não alterem pedidos antigos.
- Toda alteração de preço de produto é **auditada** automaticamente.
- Todo movimento de estoque fica registrado em um **livro-razão** (`movimentacoes_estoque`), permitindo reconciliar o saldo a qualquer momento.
- Pagamento não pode exceder o total do pedido; a quitação integral avança o status para `PAGO` automaticamente.

## Diagrama de tabelas

```mermaid
erDiagram
    CATEGORIAS ||--o{ PRODUTOS : classifica
    CLIENTES ||--o{ PEDIDOS : faz
    PEDIDOS ||--|{ ITENS_PEDIDO : contem
    PRODUTOS ||--o{ ITENS_PEDIDO : "e vendido em"
    PEDIDOS ||--o{ PAGAMENTOS : recebe
    PRODUTOS ||--o{ MOVIMENTACOES_ESTOQUE : movimenta
    PEDIDOS ||--o{ MOVIMENTACOES_ESTOQUE : origina
    PRODUTOS ||--o{ AUDITORIA_PRECOS : audita

    CLIENTES { number cliente_id PK, varchar2 nome, char tipo, varchar2 cpf_cnpj UK }
    PRODUTOS { number produto_id PK, varchar2 codigo UK, number preco_unitario, number estoque_atual }
    PEDIDOS { number pedido_id PK, number cliente_id FK, varchar2 status, number desconto_pct }
    ITENS_PEDIDO { number item_id PK, number pedido_id FK, number produto_id FK, number quantidade, number preco_unitario }
    PAGAMENTOS { number pagamento_id PK, number pedido_id FK, varchar2 forma, number valor }
    MOVIMENTACOES_ESTOQUE { number mov_id PK, number produto_id FK, char tipo, number quantidade, number pedido_id FK }
    AUDITORIA_PRECOS { number aud_id PK, number produto_id FK, number preco_anterior, number preco_novo }
```

## Tecnologias

- Oracle Database 19c/21c (sintaxe compatível com Oracle XE 21c)
- SQL e PL/SQL
- SQL*Plus / SQLcl / SQL Developer para execução dos scripts

## Estrutura do projeto

```
projeto-oracle-plsql/
├── README.md
├── RESUMO_CURRICULO.md          # bullets prontos para currículo/LinkedIn
├── GUIA_DO_PROJETO.md           # guia de estudo para entrevistas
├── validacao/                   # verificações estáticas executáveis (sem Oracle)
│   ├── README.md
│   └── verificar_estatico.py
└── sql/
    ├── 01_schema.sql            # DDL: 8 tabelas, constraints, índices, comentários
    ├── 02_dados_exemplo.sql     # massa realista e coerente (30 clientes, 24 produtos,
    │                            # 40 pedidos, 130 itens, 43 pagamentos, 140 movimentações)
    ├── 03_plsql.sql             # PACKAGE PKG_VENDAS + 2 triggers
    └── 04_consultas_relatorios.sql  # 7 relatórios gerenciais em SQL
```

## Validação estática (sem Oracle)

Antes de rodar num banco, dá para conferir a consistência interna do
projeto (schema × carga × package × relatórios × README) com um script
que só usa Python 3:

```bash
python3 validacao/verificar_estatico.py
```

São 9 checagens; o script sai com código 1 se encontrar problemas.
Detalhes e o estado atual em [`validacao/README.md`](validacao/README.md).
Isto é validação estática — nenhum SQL/PL-SQL é executado por ele.

## Como rodar

### Opção 1 — Oracle XE em container (recomendada)

```bash
docker run -d --name oracle-xe -p 1521:1521 -e ORACLE_PASSWORD=senha_forte gvenzl/oracle-xe:21
```

### Opção 2 — Oracle XE 21c instalado localmente ou instância existente (19c+)

Conecte-se com um usuário dono de schema e execute os scripts **nesta ordem**:

```sql
@sql/01_schema.sql
@sql/02_dados_exemplo.sql
@sql/03_plsql.sql
@sql/04_consultas_relatorios.sql
```

> A ordem importa: os dados de exemplo são carregados **antes** da criação dos triggers, para que a carga inicial de estoque não dispare as validações de venda (o saldo final de `produtos.estoque_atual` já reflete as vendas da massa).

### Teste rápido do fluxo completo

```sql
SET SERVEROUTPUT ON
DECLARE
    v_pedido NUMBER;
    v_fatura SYS_REFCURSOR;
BEGIN
    pkg_vendas.p_abrir_pedido(2, 'Compra de teste', v_pedido);
    pkg_vendas.p_adicionar_item(v_pedido, 3, 2);  -- 2 teclados (baixa estoque)
    pkg_vendas.p_adicionar_item(v_pedido, 4, 1);  -- 1 mouse
    pkg_vendas.p_aplicar_desconto(v_pedido, 10);  -- 10%
    pkg_vendas.p_gerar_fatura(v_pedido, v_fatura);
    pkg_vendas.p_registrar_pagamento(v_pedido, 'PIX', pkg_vendas.f_total_pedido(v_pedido));
    DBMS_OUTPUT.PUT_LINE('Pedido ' || v_pedido || ' pago. Total: ' || pkg_vendas.f_total_pedido(v_pedido));
    pkg_vendas.p_relatorio_vendas_mensais(DATE '2025-01-01', DATE '2025-12-31');
END;
/
```

## Principais funcionalidades (PKG_VENDAS)

| Rotina | Tipo | O que faz |
|---|---|---|
| `p_abrir_pedido` | Procedure | Abre pedido para cliente ativo e devolve o ID |
| `p_adicionar_item` | Procedure | Valida estoque com `FOR UPDATE`, congela preço, baixa estoque e registra a movimentação |
| `p_remover_item` | Procedure | Remove item com estorno de estoque |
| `p_aplicar_desconto` | Procedure | Aplica desconto percentual no pedido aberto |
| `p_gerar_fatura` | Procedure | Fatura o pedido e devolve as linhas da fatura via `SYS_REFCURSOR` (consumível pelo BI Publisher) |
| `p_registrar_pagamento` | Procedure | Registra pagamento, bloqueia valor excedente e marca `PAGO` na quitação |
| `p_cancelar_pedido` | Procedure | Cancela com estorno item a item via cursor explícito |
| `p_relatorio_vendas_mensais` | Procedure | Relatório via `DBMS_OUTPUT` com cursor explícito manual (OPEN/FETCH/CLOSE) |
| `f_total_pedido` / `f_total_pago` / `f_estoque_disponivel` | Functions | Cálculos reutilizáveis em SQL e PL/SQL |

**Triggers**

- `trg_produtos_auditoria_preco` — registra em `auditoria_precos` toda mudança de preço (`:OLD` × `:NEW`).
- `trg_itens_bloqueia_sem_estoque` — última linha de defesa: bloqueia `INSERT` direto em `itens_pedido` sem saldo, mesmo fora do package.

**Exceções de negócio** — faixa própria `-20001` a `-20005` via `RAISE_APPLICATION_ERROR` (cliente inativo, pedido fechado, estoque insuficiente, pagamento excedente, registro não encontrado), sempre com `ROLLBACK` no handler.

## Relatórios gerenciais (04)

1. Vendas por mês (bruto, descontos, líquido)
2. Top 10 clientes com participação % no total (função analítica)
3. Ticket médio geral e valor por forma de pagamento
4. Produtos parados e capital imobilizado em estoque
5. Ranking de produtos por categoria (`RANK() OVER (PARTITION BY ...)`)
6. Funil de pedidos por status
7. Reconciliação de estoque: saldo × livro-razão de movimentações

## Próximos passos (evolução natural)

- Particionamento da tabela de pedidos por data em volumes maiores
- Relatório em BI Publisher consumindo `p_gerar_fatura` via `REF CURSOR`
- API REST com Oracle REST Data Services (ORDS) expondo as rotinas do package
- Testes automatizados com utPLSQL

---
*Projeto desenvolvido para fins de estudo e portfólio, com dados fictícios.*
