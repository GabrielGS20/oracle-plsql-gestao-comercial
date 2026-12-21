# Resumo para currículo / LinkedIn

## Título sugerido do projeto

**Sistema de Gestão Comercial em Oracle — Modelagem Relacional, PL/SQL e Relatórios Gerenciais**

## Bullets (copiar e colar)

- Projetei e implementei um banco de dados **Oracle** completo (8 tabelas) para um sistema de gestão comercial, com modelagem relacional normalizada, integridade referencial (PK/FK/UNIQUE/CHECK), colunas IDENTITY, índices justificados e dicionário de dados documentado com `COMMENT ON`.
- Desenvolvi em **PL/SQL** o package `PKG_VENDAS` com as regras de negócio de vendas — abertura de pedido, baixa de estoque transacional com `SELECT ... FOR UPDATE`, desconto, faturamento via `SYS_REFCURSOR`, pagamentos e cancelamento com estorno — incluindo tratamento de exceções de negócio com `RAISE_APPLICATION_ERROR` e triggers de auditoria de preço e de bloqueio de venda sem estoque.
- Criei relatórios gerenciais em **SQL Oracle** no padrão de consumo do BI Publisher/OTBI, usando `NVL`, `CASE`, `DECODE`, `TO_CHAR` e funções analíticas (`RANK() OVER`, `SUM() OVER`, `PARTITION BY`) para vendas por mês, top clientes, ticket médio, produtos parados e reconciliação de estoque.
- Estruturei o repositório com scripts versionáveis e ordenados (DDL, carga de dados coerente, camada PL/SQL e relatórios), reproduzível em Oracle XE 21c via container Docker.

## Versão curta (uma linha, para a seção de projetos)

Sistema comercial em Oracle Database: modelagem relacional, package PL/SQL com regras de negócio e triggers, e relatórios gerenciais em SQL analítico (BI Publisher style).
