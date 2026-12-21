-- =============================================================================
-- Projeto : Sistema de Gestão Comercial em Oracle
-- Arquivo : 04_consultas_relatorios.sql
-- Autor   : Gabriel Guedes de Sousa
-- Descrição: Relatórios gerenciais em SQL Oracle, no estilo das consultas que
--            alimentam relatórios de BI Publisher / OTBI: formatação com
--            TO_CHAR, tratamento de nulos com NVL, condicionais com CASE e
--            DECODE, agrupamentos e funções analíticas (OVER / PARTITION BY).
--            Executar depois de 01, 02 e 03.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1) VENDAS POR MÊS: quantidade de pedidos, valor bruto, desconto e líquido
-- -----------------------------------------------------------------------------
SELECT TO_CHAR(p.data_pedido, 'YYYY-MM')                              AS mes,
       TO_CHAR(p.data_pedido, 'TMMonth', 'NLS_DATE_LANGUAGE=PORTUGUESE') AS nome_mes,
       COUNT(DISTINCT p.pedido_id)                                    AS pedidos,
       SUM(i.quantidade)                                              AS itens_vendidos,
       SUM(i.quantidade * i.preco_unitario)                           AS valor_bruto,
       SUM(i.quantidade * i.preco_unitario * (p.desconto_pct / 100))  AS descontos,
       SUM(i.quantidade * i.preco_unitario * (1 - p.desconto_pct / 100)) AS valor_liquido
  FROM pedidos p
  JOIN itens_pedido i ON i.pedido_id = p.pedido_id
 WHERE p.status <> 'CANCELADO'
 GROUP BY TO_CHAR(p.data_pedido, 'YYYY-MM'),
          TO_CHAR(p.data_pedido, 'TMMonth', 'NLS_DATE_LANGUAGE=PORTUGUESE')
 ORDER BY mes;

-- -----------------------------------------------------------------------------
-- 2) TOP 10 CLIENTES POR VALOR COMPRADO (+ participação % no total geral
--    calculada com função analítica SUM() OVER ())
-- -----------------------------------------------------------------------------
SELECT cliente,
       cidade_uf,
       pedidos,
       valor_comprado,
       ROUND(valor_comprado * 100 / SUM(valor_comprado) OVER (), 2) AS pct_do_total,
       RANK() OVER (ORDER BY valor_comprado DESC)                   AS posicao
  FROM (
        SELECT c.nome || DECODE(c.tipo, 'J', ' (PJ)', 'F', ' (PF)', '') AS cliente,
               c.cidade || '/' || c.uf                              AS cidade_uf,
               COUNT(DISTINCT p.pedido_id)                          AS pedidos,
               SUM(i.quantidade * i.preco_unitario
                   * (1 - p.desconto_pct / 100))                    AS valor_comprado
          FROM clientes c
          JOIN pedidos      p ON p.cliente_id = c.cliente_id
          JOIN itens_pedido i ON i.pedido_id  = p.pedido_id
         WHERE p.status IN ('FATURADO', 'PAGO', 'ENVIADO', 'ENTREGUE')
         GROUP BY c.nome, c.tipo, c.cidade, c.uf
       )
 ORDER BY valor_comprado DESC
 FETCH FIRST 10 ROWS ONLY;

-- -----------------------------------------------------------------------------
-- 3) TICKET MÉDIO: geral e por forma de pagamento
-- -----------------------------------------------------------------------------
-- 3a) Ticket médio geral (pedidos não cancelados)
SELECT COUNT(DISTINCT pedido_id)                              AS pedidos,
       ROUND(AVG(total_pedido), 2)                            AS ticket_medio,
       MIN(total_pedido)                                      AS menor_pedido,
       MAX(total_pedido)                                      AS maior_pedido
  FROM (
        SELECT p.pedido_id,
               SUM(i.quantidade * i.preco_unitario
                   * (1 - p.desconto_pct / 100))              AS total_pedido
          FROM pedidos p
          JOIN itens_pedido i ON i.pedido_id = p.pedido_id
         WHERE p.status <> 'CANCELADO'
         GROUP BY p.pedido_id, p.desconto_pct
       );

-- 3b) Valor recebido por forma de pagamento
SELECT CASE forma
           WHEN 'PIX'            THEN 'Pix'
           WHEN 'CARTAO_CREDITO' THEN 'Cartão de crédito'
           WHEN 'CARTAO_DEBITO'  THEN 'Cartão de débito'
           WHEN 'BOLETO'         THEN 'Boleto'
           WHEN 'DINHEIRO'       THEN 'Dinheiro'
           ELSE forma
       END                          AS forma_pagamento,
       COUNT(*)                     AS qtd_pagamentos,
       SUM(valor)                   AS valor_recebido,
       ROUND(AVG(valor), 2)         AS valor_medio,
       NVL(AVG(NULLIF(parcelas, 1)), 0) AS media_parcelas_cartao
  FROM pagamentos
 GROUP BY forma
 ORDER BY valor_recebido DESC;

-- -----------------------------------------------------------------------------
-- 4) PRODUTOS PARADOS: sem nenhuma venda no período (ou nunca vendidos),
--    com o capital imobilizado em estoque — clássico relatório de giro.
-- -----------------------------------------------------------------------------
SELECT pr.codigo,
       pr.nome,
       cat.nome                                            AS categoria,
       pr.estoque_atual,
       pr.preco_unitario,
       pr.estoque_atual * pr.preco_unitario                AS capital_parado,
       NVL(TO_CHAR(MAX(p.data_pedido), 'DD/MM/YYYY'), 'Nunca vendido') AS ultima_venda
  FROM produtos pr
  JOIN categorias cat ON cat.categoria_id = pr.categoria_id
  LEFT JOIN itens_pedido i ON i.produto_id = pr.produto_id
  LEFT JOIN pedidos      p ON p.pedido_id  = i.pedido_id
                          AND p.status <> 'CANCELADO'
 GROUP BY pr.codigo, pr.nome, cat.nome,
          pr.estoque_atual, pr.preco_unitario
HAVING MAX(p.data_pedido) IS NULL
    OR MAX(p.data_pedido) < ADD_MONTHS(TRUNC(SYSDATE), -6)
 ORDER BY capital_parado DESC;

-- -----------------------------------------------------------------------------
-- 5) RANKING DE PRODUTOS POR CATEGORIA (função analítica RANK com PARTITION BY)
-- -----------------------------------------------------------------------------
SELECT categoria,
       codigo,
       produto,
       qtd_vendida,
       receita,
       RANK() OVER (PARTITION BY categoria ORDER BY receita DESC) AS rank_na_categoria
  FROM (
        SELECT cat.nome                              AS categoria,
               pr.codigo,
               pr.nome                               AS produto,
               SUM(i.quantidade)                     AS qtd_vendida,
               SUM(i.quantidade * i.preco_unitario)  AS receita
          FROM produtos pr
          JOIN categorias   cat ON cat.categoria_id = pr.categoria_id
          JOIN itens_pedido i   ON i.produto_id     = pr.produto_id
          JOIN pedidos      p   ON p.pedido_id      = i.pedido_id
         WHERE p.status <> 'CANCELADO'
         GROUP BY cat.nome, pr.codigo, pr.nome
       )
 ORDER BY categoria, rank_na_categoria;

-- -----------------------------------------------------------------------------
-- 6) RESUMO POR STATUS DO PEDIDO (funil operacional)
-- -----------------------------------------------------------------------------
SELECT DECODE(status,
              'ABERTO',    '1. Aberto',
              'FATURADO',  '2. Faturado',
              'PAGO',      '3. Pago',
              'ENVIADO',   '4. Enviado',
              'ENTREGUE',  '5. Entregue',
              'CANCELADO', '6. Cancelado',
              status)                                     AS etapa,
       COUNT(*)                                           AS pedidos,
       NVL(SUM(total), 0)                                 AS valor_total
  FROM (
        SELECT p.pedido_id,
               p.status,
               (SELECT SUM(i.quantidade * i.preco_unitario
                          * (1 - p.desconto_pct / 100))
                  FROM itens_pedido i
                 WHERE i.pedido_id = p.pedido_id)         AS total
          FROM pedidos p
       )
 GROUP BY status
 ORDER BY etapa;

-- -----------------------------------------------------------------------------
-- 7) RECONCILIAÇÃO DE ESTOQUE: saldo da tabela x soma das movimentações
--    (deve retornar zero linhas se o livro-razão estiver íntegro)
-- -----------------------------------------------------------------------------
SELECT pr.codigo,
       pr.nome,
       pr.estoque_atual,
       NVL(SUM(DECODE(m.tipo, 'E', m.quantidade, 'S', -m.quantidade)), 0) AS saldo_calculado
  FROM produtos pr
  LEFT JOIN movimentacoes_estoque m ON m.produto_id = pr.produto_id
 GROUP BY pr.codigo, pr.nome, pr.estoque_atual
HAVING pr.estoque_atual <>
       NVL(SUM(DECODE(m.tipo, 'E', m.quantidade, 'S', -m.quantidade)), 0);
