-- =============================================================================
-- Projeto : Sistema de Gestão Comercial em Oracle
-- Arquivo : 03_plsql.sql
-- Autor   : Gabriel Guedes de Sousa
-- Descrição: Camada de regras de negócio em PL/SQL.
--            - PACKAGE PKG_VENDAS (spec + body): abertura de pedido, itens com
--              baixa de estoque, desconto, faturamento, pagamento e relatórios.
--            - TRIGGERS: auditoria de preço e trava de venda sem estoque.
--            Executar DEPOIS de 01_schema.sql e 02_dados_exemplo.sql.
-- =============================================================================

-- =============================================================================
-- PACKAGE — ESPECIFICAÇÃO
-- =============================================================================
CREATE OR REPLACE PACKAGE pkg_vendas AS

    -- Exceções de negócio (mapeadas para códigos -20xxx via RAISE_APPLICATION_ERROR)
    e_cliente_inativo      EXCEPTION;
    e_pedido_fechado       EXCEPTION;
    e_estoque_insuficiente EXCEPTION;
    e_pagamento_excedente  EXCEPTION;

    -- Retorna o saldo atual de estoque de um produto.
    FUNCTION f_estoque_disponivel (p_produto_id IN NUMBER) RETURN NUMBER;

    -- Retorna o total do pedido (itens - desconto do cabeçalho), com 2 casas.
    FUNCTION f_total_pedido (p_pedido_id IN NUMBER) RETURN NUMBER;

    -- Retorna o total já pago de um pedido.
    FUNCTION f_total_pago (p_pedido_id IN NUMBER) RETURN NUMBER;

    -- Abre um pedido (status ABERTO) para um cliente ativo e retorna o ID gerado.
    PROCEDURE p_abrir_pedido (
        p_cliente_id  IN  NUMBER,
        p_observacao  IN  VARCHAR2 DEFAULT NULL,
        p_pedido_id   OUT NUMBER
    );

    -- Adiciona um item ao pedido: valida status/estoque, congela o preço,
    -- dá baixa no estoque e registra a movimentação de saída.
    PROCEDURE p_adicionar_item (
        p_pedido_id   IN NUMBER,
        p_produto_id  IN NUMBER,
        p_quantidade  IN NUMBER
    );

    -- Remove um item do pedido e devolve a quantidade ao estoque.
    PROCEDURE p_remover_item (
        p_pedido_id  IN NUMBER,
        p_produto_id IN NUMBER
    );

    -- Aplica desconto percentual (0 a 100) sobre o total do pedido aberto.
    PROCEDURE p_aplicar_desconto (
        p_pedido_id  IN NUMBER,
        p_desconto_pct IN NUMBER
    );

    -- Fatura o pedido (ABERTO -> FATURADO) e devolve, via cursor de referência,
    -- as linhas da fatura (itens, subtotais, desconto e total).
    PROCEDURE p_gerar_fatura (
        p_pedido_id IN  NUMBER,
        p_fatura    OUT SYS_REFCURSOR
    );

    -- Registra um pagamento. Se o total pago atingir o total do pedido
    -- faturado, o status avança automaticamente para PAGO.
    PROCEDURE p_registrar_pagamento (
        p_pedido_id IN NUMBER,
        p_forma     IN VARCHAR2,
        p_valor     IN NUMBER,
        p_parcelas  IN NUMBER DEFAULT 1
    );

    -- Cancela um pedido aberto/faturado sem pagamentos integrais,
    -- devolvendo todos os itens ao estoque.
    PROCEDURE p_cancelar_pedido (p_pedido_id IN NUMBER);

    -- Relatório gerencial via DBMS_OUTPUT usando CURSOR EXPLÍCITO:
    -- total vendido por mês dentro do período informado.
    PROCEDURE p_relatorio_vendas_mensais (
        p_data_ini IN DATE,
        p_data_fim IN DATE
    );

END pkg_vendas;
/

-- =============================================================================
-- PACKAGE — CORPO
-- =============================================================================
CREATE OR REPLACE PACKAGE BODY pkg_vendas AS

    -- -------------------------------------------------------------------------
    -- Constantes de erro de negócio (faixa reservada -20001 a -20999)
    -- -------------------------------------------------------------------------
    c_err_cliente_inativo CONSTANT NUMBER := -20001;
    c_err_pedido_fechado  CONSTANT NUMBER := -20002;
    c_err_estoque         CONSTANT NUMBER := -20003;
    c_err_pagamento       CONSTANT NUMBER := -20004;
    c_err_nao_encontrado  CONSTANT NUMBER := -20005;
    c_err_validacao       CONSTANT NUMBER := -20006;

    -- -------------------------------------------------------------------------
    -- Procedure privada: valida se o pedido existe e está ABERTO.
    -- -------------------------------------------------------------------------
    PROCEDURE valida_pedido_aberto (p_pedido_id IN NUMBER) IS
        v_status pedidos.status%TYPE;
    BEGIN
        SELECT status
          INTO v_status
          FROM pedidos
         WHERE pedido_id = p_pedido_id;

        IF v_status <> 'ABERTO' THEN
            RAISE e_pedido_fechado;
        END IF;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RAISE_APPLICATION_ERROR(c_err_nao_encontrado,
                'Pedido ' || p_pedido_id || ' não encontrado.');
        WHEN e_pedido_fechado THEN
            RAISE_APPLICATION_ERROR(c_err_pedido_fechado,
                'Pedido ' || p_pedido_id || ' não está ABERTO (status atual: '
                || v_status || ').');
    END valida_pedido_aberto;

    -- -------------------------------------------------------------------------
    FUNCTION f_estoque_disponivel (p_produto_id IN NUMBER) RETURN NUMBER IS
        v_estoque produtos.estoque_atual%TYPE;
    BEGIN
        SELECT estoque_atual
          INTO v_estoque
          FROM produtos
         WHERE produto_id = p_produto_id;

        RETURN v_estoque;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RAISE_APPLICATION_ERROR(c_err_nao_encontrado,
                'Produto ' || p_produto_id || ' não encontrado.');
    END f_estoque_disponivel;

    -- -------------------------------------------------------------------------
    FUNCTION f_total_pedido (p_pedido_id IN NUMBER) RETURN NUMBER IS
        v_subtotal NUMBER(14,2);
        v_desconto pedidos.desconto_pct%TYPE;
    BEGIN
        SELECT NVL(SUM(quantidade * preco_unitario), 0)
          INTO v_subtotal
          FROM itens_pedido
         WHERE pedido_id = p_pedido_id;

        SELECT desconto_pct
          INTO v_desconto
          FROM pedidos
         WHERE pedido_id = p_pedido_id;

        RETURN ROUND(v_subtotal * (1 - v_desconto / 100), 2);
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RAISE_APPLICATION_ERROR(c_err_nao_encontrado,
                'Pedido ' || p_pedido_id || ' não encontrado.');
    END f_total_pedido;

    -- -------------------------------------------------------------------------
    FUNCTION f_total_pago (p_pedido_id IN NUMBER) RETURN NUMBER IS
        v_total NUMBER(14,2);
    BEGIN
        SELECT NVL(SUM(valor), 0)
          INTO v_total
          FROM pagamentos
         WHERE pedido_id = p_pedido_id;

        RETURN v_total;
    END f_total_pago;

    -- -------------------------------------------------------------------------
    PROCEDURE p_abrir_pedido (
        p_cliente_id IN  NUMBER,
        p_observacao IN  VARCHAR2 DEFAULT NULL,
        p_pedido_id  OUT NUMBER
    ) IS
        v_ativo clientes.ativo%TYPE;
    BEGIN
        SELECT ativo
          INTO v_ativo
          FROM clientes
         WHERE cliente_id = p_cliente_id;

        IF v_ativo <> 'S' THEN
            RAISE e_cliente_inativo;
        END IF;

        INSERT INTO pedidos (cliente_id, observacao)
        VALUES (p_cliente_id, p_observacao)
        RETURNING pedido_id INTO p_pedido_id;

        COMMIT;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RAISE_APPLICATION_ERROR(c_err_nao_encontrado,
                'Cliente ' || p_cliente_id || ' não encontrado.');
        WHEN e_cliente_inativo THEN
            RAISE_APPLICATION_ERROR(c_err_cliente_inativo,
                'Cliente ' || p_cliente_id || ' está inativo e não pode abrir pedidos.');
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END p_abrir_pedido;

    -- -------------------------------------------------------------------------
    PROCEDURE p_adicionar_item (
        p_pedido_id  IN NUMBER,
        p_produto_id IN NUMBER,
        p_quantidade IN NUMBER
    ) IS
        v_preco    produtos.preco_unitario%TYPE;
        v_estoque  produtos.estoque_atual%TYPE;
        v_ativo    produtos.ativo%TYPE;
    BEGIN
        IF p_quantidade IS NULL OR p_quantidade <= 0 THEN
            RAISE_APPLICATION_ERROR(c_err_validacao,
                'Quantidade deve ser maior que zero.');
        END IF;

        valida_pedido_aberto(p_pedido_id);

        -- Trava a linha do produto até o fim da transação: impede que duas
        -- sessões vendam o mesmo saldo ao mesmo tempo (condição de corrida).
        SELECT preco_unitario, estoque_atual, ativo
          INTO v_preco, v_estoque, v_ativo
          FROM produtos
         WHERE produto_id = p_produto_id
           FOR UPDATE;

        IF v_ativo <> 'S' THEN
            RAISE_APPLICATION_ERROR(c_err_nao_encontrado,
                'Produto ' || p_produto_id || ' está inativo para venda.');
        END IF;

        IF v_estoque < p_quantidade THEN
            RAISE e_estoque_insuficiente;
        END IF;

        -- Se o produto já está no pedido, soma a quantidade (a UK
        -- uk_itens_pedido_produto garante um item por produto/pedido).
        MERGE INTO itens_pedido ip
        USING (SELECT p_pedido_id AS pedido_id, p_produto_id AS produto_id
                 FROM dual) s
           ON (ip.pedido_id = s.pedido_id AND ip.produto_id = s.produto_id)
         WHEN MATCHED THEN
            UPDATE SET ip.quantidade = ip.quantidade + p_quantidade
         WHEN NOT MATCHED THEN
            INSERT (pedido_id, produto_id, quantidade, preco_unitario)
            VALUES (p_pedido_id, p_produto_id, p_quantidade, v_preco);

        -- Baixa de estoque + livro-razão de movimentações.
        UPDATE produtos
           SET estoque_atual = estoque_atual - p_quantidade
         WHERE produto_id = p_produto_id;

        INSERT INTO movimentacoes_estoque
            (produto_id, tipo, quantidade, motivo, pedido_id)
        VALUES
            (p_produto_id, 'S', p_quantidade,
             'Venda - pedido ' || p_pedido_id, p_pedido_id);

        COMMIT;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(c_err_nao_encontrado,
                'Produto ' || p_produto_id || ' não encontrado.');
        WHEN e_estoque_insuficiente THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(c_err_estoque,
                'Estoque insuficiente para o produto ' || p_produto_id
                || ': disponível ' || v_estoque || ', solicitado ' || p_quantidade || '.');
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END p_adicionar_item;

    -- -------------------------------------------------------------------------
    PROCEDURE p_remover_item (
        p_pedido_id  IN NUMBER,
        p_produto_id IN NUMBER
    ) IS
        v_quantidade itens_pedido.quantidade%TYPE;
    BEGIN
        valida_pedido_aberto(p_pedido_id);

        SELECT quantidade
          INTO v_quantidade
          FROM itens_pedido
         WHERE pedido_id  = p_pedido_id
           AND produto_id = p_produto_id;

        DELETE FROM itens_pedido
         WHERE pedido_id  = p_pedido_id
           AND produto_id = p_produto_id;

        -- Estorno: devolve a quantidade ao estoque e registra a entrada.
        UPDATE produtos
           SET estoque_atual = estoque_atual + v_quantidade
         WHERE produto_id = p_produto_id;

        INSERT INTO movimentacoes_estoque
            (produto_id, tipo, quantidade, motivo, pedido_id)
        VALUES
            (p_produto_id, 'E', v_quantidade,
             'Estorno de item - pedido ' || p_pedido_id, p_pedido_id);

        COMMIT;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(c_err_nao_encontrado,
                'Item (pedido ' || p_pedido_id || ', produto ' || p_produto_id
                || ') não encontrado.');
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END p_remover_item;

    -- -------------------------------------------------------------------------
    PROCEDURE p_aplicar_desconto (
        p_pedido_id    IN NUMBER,
        p_desconto_pct IN NUMBER
    ) IS
    BEGIN
        IF p_desconto_pct IS NULL OR p_desconto_pct NOT BETWEEN 0 AND 100 THEN
            RAISE_APPLICATION_ERROR(c_err_validacao,
                'Desconto deve estar entre 0 e 100 (%).');
        END IF;

        valida_pedido_aberto(p_pedido_id);

        UPDATE pedidos
           SET desconto_pct = p_desconto_pct
         WHERE pedido_id = p_pedido_id;

        COMMIT;
    END p_aplicar_desconto;

    -- -------------------------------------------------------------------------
    PROCEDURE p_gerar_fatura (
        p_pedido_id IN  NUMBER,
        p_fatura    OUT SYS_REFCURSOR
    ) IS
        v_status   pedidos.status%TYPE;
        v_qtd_itens NUMBER;
    BEGIN
        SELECT status
          INTO v_status
          FROM pedidos
         WHERE pedido_id = p_pedido_id;

        IF v_status <> 'ABERTO' THEN
            RAISE_APPLICATION_ERROR(c_err_pedido_fechado,
                'Só é possível faturar pedido ABERTO (status atual: '
                || v_status || ').');
        END IF;

        SELECT COUNT(*)
          INTO v_qtd_itens
          FROM itens_pedido
         WHERE pedido_id = p_pedido_id;

        IF v_qtd_itens = 0 THEN
            RAISE_APPLICATION_ERROR(c_err_pedido_fechado,
                'Pedido ' || p_pedido_id || ' não possui itens para faturar.');
        END IF;

        UPDATE pedidos
           SET status = 'FATURADO'
         WHERE pedido_id = p_pedido_id;

        COMMIT;  -- confirma o faturamento ANTES de abrir o cursor de saída

        -- Fatura = visão consolidada do pedido, pronta para consumo por uma
        -- ferramenta de relatório (ex.: BI Publisher) ou pela aplicação.
        OPEN p_fatura FOR
            SELECT p.pedido_id,
                   c.nome                                   AS cliente,
                   pr.codigo                                AS codigo_produto,
                   pr.nome                                   AS produto,
                   i.quantidade,
                   i.preco_unitario,
                   i.quantidade * i.preco_unitario          AS subtotal_item,
                   p.desconto_pct,
                   f_total_pedido(p.pedido_id)              AS total_pedido
              FROM pedidos p
              JOIN clientes    c  ON c.cliente_id  = p.cliente_id
              JOIN itens_pedido i ON i.pedido_id   = p.pedido_id
              JOIN produtos    pr ON pr.produto_id = i.produto_id
             WHERE p.pedido_id = p_pedido_id
             ORDER BY pr.nome;

    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(c_err_nao_encontrado,
                'Pedido ' || p_pedido_id || ' não encontrado.');
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END p_gerar_fatura;

    -- -------------------------------------------------------------------------
    PROCEDURE p_registrar_pagamento (
        p_pedido_id IN NUMBER,
        p_forma     IN VARCHAR2,
        p_valor     IN NUMBER,
        p_parcelas  IN NUMBER DEFAULT 1
    ) IS
        v_status pedidos.status%TYPE;
        v_total  NUMBER(14,2);
        v_pago   NUMBER(14,2);
    BEGIN
        IF p_valor IS NULL OR p_valor <= 0 THEN
            RAISE_APPLICATION_ERROR(c_err_pagamento,
                'Valor do pagamento deve ser maior que zero.');
        END IF;

        SELECT status
          INTO v_status
          FROM pedidos
         WHERE pedido_id = p_pedido_id;

        IF v_status NOT IN ('FATURADO', 'PAGO') THEN
            RAISE_APPLICATION_ERROR(c_err_pedido_fechado,
                'Pagamento só é aceito em pedido FATURADO (status atual: '
                || v_status || ').');
        END IF;

        v_total := f_total_pedido(p_pedido_id);
        v_pago  := f_total_pago(p_pedido_id);

        IF v_pago + p_valor > v_total THEN
            RAISE e_pagamento_excedente;
        END IF;

        INSERT INTO pagamentos (pedido_id, forma, valor, parcelas)
        VALUES (p_pedido_id, UPPER(p_forma), p_valor, NVL(p_parcelas, 1));

        -- Quitação integral: avança o fluxo automaticamente.
        IF v_pago + p_valor = v_total THEN
            UPDATE pedidos
               SET status = 'PAGO'
             WHERE pedido_id = p_pedido_id;
        END IF;

        COMMIT;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(c_err_nao_encontrado,
                'Pedido ' || p_pedido_id || ' não encontrado.');
        WHEN e_pagamento_excedente THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(c_err_pagamento,
                'Pagamento excede o saldo do pedido ' || p_pedido_id
                || ': total ' || v_total || ', já pago ' || v_pago || '.');
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END p_registrar_pagamento;

    -- -------------------------------------------------------------------------
    PROCEDURE p_cancelar_pedido (p_pedido_id IN NUMBER) IS
        v_status pedidos.status%TYPE;

        -- Cursor explícito sobre os itens, para estornar o estoque item a item.
        CURSOR c_itens IS
            SELECT produto_id, quantidade
              FROM itens_pedido
             WHERE pedido_id = p_pedido_id;
    BEGIN
        SELECT status
          INTO v_status
          FROM pedidos
         WHERE pedido_id = p_pedido_id;

        IF v_status NOT IN ('ABERTO', 'FATURADO') THEN
            RAISE_APPLICATION_ERROR(c_err_pedido_fechado,
                'Só é possível cancelar pedido ABERTO ou FATURADO '
                || '(status atual: ' || v_status || ').');
        END IF;

        FOR r IN c_itens LOOP
            UPDATE produtos
               SET estoque_atual = estoque_atual + r.quantidade
             WHERE produto_id = r.produto_id;

            INSERT INTO movimentacoes_estoque
                (produto_id, tipo, quantidade, motivo, pedido_id)
            VALUES
                (r.produto_id, 'E', r.quantidade,
                 'Estorno por cancelamento - pedido ' || p_pedido_id, p_pedido_id);
        END LOOP;

        UPDATE pedidos
           SET status = 'CANCELADO'
         WHERE pedido_id = p_pedido_id;

        COMMIT;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            ROLLBACK;
            RAISE_APPLICATION_ERROR(c_err_nao_encontrado,
                'Pedido ' || p_pedido_id || ' não encontrado.');
        WHEN OTHERS THEN
            ROLLBACK;
            RAISE;
    END p_cancelar_pedido;

    -- -------------------------------------------------------------------------
    PROCEDURE p_relatorio_vendas_mensais (
        p_data_ini IN DATE,
        p_data_fim IN DATE
    ) IS
        -- CURSOR EXPLÍCITO: abertura, fetch e fechamento controlados
        -- manualmente, linha a linha, acumulando o total do período.
        CURSOR c_vendas IS
            SELECT TO_CHAR(p.data_pedido, 'YYYY-MM')        AS mes,
                   COUNT(DISTINCT p.pedido_id)              AS qtd_pedidos,
                   SUM(i.quantidade * i.preco_unitario)     AS valor_bruto,
                   SUM(i.quantidade * i.preco_unitario
                       * (1 - p.desconto_pct / 100))        AS valor_liquido
              FROM pedidos p
              JOIN itens_pedido i ON i.pedido_id = p.pedido_id
             WHERE p.status <> 'CANCELADO'
               AND p.data_pedido >= p_data_ini
               AND p.data_pedido <  p_data_fim + 1
             GROUP BY TO_CHAR(p.data_pedido, 'YYYY-MM')
             ORDER BY 1;

        r_venda      c_vendas%ROWTYPE;
        v_total_liq  NUMBER(16,2) := 0;
    BEGIN
        DBMS_OUTPUT.PUT_LINE('RELATÓRIO DE VENDAS MENSAIS');
        DBMS_OUTPUT.PUT_LINE('Período: ' || TO_CHAR(p_data_ini, 'DD/MM/YYYY')
                             || ' a ' || TO_CHAR(p_data_fim, 'DD/MM/YYYY'));
        DBMS_OUTPUT.PUT_LINE(RPAD('-', 62, '-'));

        OPEN c_vendas;
        LOOP
            FETCH c_vendas INTO r_venda;
            EXIT WHEN c_vendas%NOTFOUND;

            v_total_liq := v_total_liq + r_venda.valor_liquido;

            DBMS_OUTPUT.PUT_LINE(
                r_venda.mes
                || ' | pedidos: ' || LPAD(r_venda.qtd_pedidos, 3)
                || ' | bruto: '   || LPAD(TO_CHAR(r_venda.valor_bruto,   'FM999G999G990D00'), 14)
                || ' | líquido: ' || LPAD(TO_CHAR(r_venda.valor_liquido, 'FM999G999G990D00'), 14));
        END LOOP;
        CLOSE c_vendas;

        DBMS_OUTPUT.PUT_LINE(RPAD('-', 62, '-'));
        DBMS_OUTPUT.PUT_LINE('TOTAL LÍQUIDO DO PERÍODO: '
            || TO_CHAR(v_total_liq, 'FM999G999G990D00'));
    END p_relatorio_vendas_mensais;

END pkg_vendas;
/

-- =============================================================================
-- TRIGGERS
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Auditoria de preço: toda alteração em PRODUTOS.preco_unitario é registrada.
-- BEFORE UPDATE + :OLD/:NEW; não lê a própria tabela (sem mutating table).
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_produtos_auditoria_preco
    BEFORE UPDATE OF preco_unitario ON produtos
    FOR EACH ROW
BEGIN
    IF :OLD.preco_unitario <> :NEW.preco_unitario THEN
        INSERT INTO auditoria_precos (produto_id, preco_anterior, preco_novo, usuario)
        VALUES (:NEW.produto_id, :OLD.preco_unitario, :NEW.preco_unitario, USER);
    END IF;
END;
/

-- -----------------------------------------------------------------------------
-- Trava de estoque: última linha de defesa para INSERTs diretos em
-- ITENS_PEDIDO (fora do package). Consulta PRODUTOS (outra tabela), logo não
-- há erro de mutating table. O fluxo normal (PKG_VENDAS.p_adicionar_item)
-- valida antes, com mensagem mais rica e baixa transacional completa.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE TRIGGER trg_itens_bloqueia_sem_estoque
    BEFORE INSERT ON itens_pedido
    FOR EACH ROW
DECLARE
    v_estoque produtos.estoque_atual%TYPE;
BEGIN
    SELECT estoque_atual
      INTO v_estoque
      FROM produtos
     WHERE produto_id = :NEW.produto_id;

    IF v_estoque < :NEW.quantidade THEN
        RAISE_APPLICATION_ERROR(-20003,
            'Venda bloqueada: estoque insuficiente para o produto '
            || :NEW.produto_id || ' (disponível: ' || v_estoque || ').');
    END IF;
EXCEPTION
    WHEN NO_DATA_FOUND THEN
        RAISE_APPLICATION_ERROR(-20005,
            'Produto ' || :NEW.produto_id || ' não encontrado.');
END;
/

-- =============================================================================
-- EXEMPLO DE USO (descomentar para testar em uma sessão SQL*Plus/SQLcl)
-- =============================================================================
-- SET SERVEROUTPUT ON
-- DECLARE
--     v_pedido NUMBER;
--     v_fatura SYS_REFCURSOR;
-- BEGIN
--     pkg_vendas.p_abrir_pedido(2, 'Compra de teste', v_pedido);
--     pkg_vendas.p_adicionar_item(v_pedido, 3, 2);   -- 2 teclados
--     pkg_vendas.p_adicionar_item(v_pedido, 4, 1);   -- 1 mouse
--     pkg_vendas.p_aplicar_desconto(v_pedido, 10);   -- 10% de desconto
--     pkg_vendas.p_gerar_fatura(v_pedido, v_fatura);
--     pkg_vendas.p_registrar_pagamento(v_pedido, 'PIX',
--         pkg_vendas.f_total_pedido(v_pedido));
--     DBMS_OUTPUT.PUT_LINE('Pedido ' || v_pedido || ' pago. Total: '
--         || pkg_vendas.f_total_pedido(v_pedido));
--     pkg_vendas.p_relatorio_vendas_mensais(DATE '2025-01-01', DATE '2025-12-31');
-- END;
-- /
