# Validação estática

Suíte de verificações de consistência do projeto que roda **sem Oracle**
(só Python 3, biblioteca padrão), lendo os arquivos `.sql` e o `README.md`.
É validação **estática** — nenhum SQL/PL-SQL é executado em banco.

```bash
python3 validacao/verificar_estatico.py
```

Saída: uma linha por checagem (`[OK]` ou `[PROBLEMA]`) e um resumo.
Código de saída `0` = tudo certo; `1` = há problemas (achados reais a
corrigir, não erro do script).

## O que é verificado

1. Arquivos `01`–`04` presentes, na ordem de execução documentada.
2. Paridade spec × body do `PACKAGE pkg_vendas` (toda rotina pública
   declarada tem implementação).
3. Toda `FOREIGN KEY` coberta por índice, PK ou UNIQUE com a coluna da FK
   como primeira coluna.
4. Tabelas com `IDENTITY` que recebem INSERT com ID explícito na carga
   têm `START WITH LIMIT VALUE` ao fim da carga (senão a sequence fica
   dessincronizada e o próximo INSERT sem ID pode falhar com ORA-00001).
5. Funções da própria package chamadas dentro de SQL embutido
   (ex.: `OPEN ... FOR SELECT`) estão qualificadas (`pkg_vendas.<função>`).
6. Exceções públicas da spec têm `PRAGMA EXCEPTION_INIT` ligando o nome
   ao código `-20xxx`.
7. A faixa de códigos de erro documentada no README cobre todas as
   constantes `c_err_*` do corpo da package.
8. As contagens de INSERTs da carga (`02`) batem com os totais declarados
   no rodapé do próprio arquivo.
9. Tabelas usadas nos relatórios (`04`) existem no schema (`01`).

## Estado atual (29/12/2026)

Primeira execução: **4 checagens OK, 5 com problema** — todos os problemas
são achados reais da revisão de código, registrados para correção nas
próximas rodadas:

- FK `movimentacoes_estoque.pedido_id` sem índice;
- sequences IDENTITY dessincronizadas em 7 tabelas após a carga;
- `f_total_pedido` sem qualificação dentro do SQL de `p_gerar_fatura`;
- 4 exceções públicas sem `PRAGMA EXCEPTION_INIT`;
- README documenta a faixa `-20001` a `-20005`, mas o código usa `-20006`.
