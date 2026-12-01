# Módulo Marketplace Integrado ao Estoque e Mercado Pago – Direct Gest

## 1. Visão Geral e Arquitetura

O módulo **Marketplace** transforma o estoque de cada empresa cadastrada no Direct Gest em um canal de vendas online completo (e-commerce multi-tenant), separando claramente o ambiente administrativo da loja virtual pública:

- **Ambiente Administrativo da Empresa (`/orcafacil/marketplace`)**: Acessado pelo menu lateral **Marketplace**. Centraliza os indicadores em tempo real, listagem e filtros de pedidos, detalhamento completo, controle de status operacional, cancelamento/estorno e relatórios comerciais.
- **Configuração de Pagamento por Empresa (`/settings/organization`)**: Seção **Integração Mercado Pago • Marketplace**, onde cada empresa configura suas próprias credenciais do Mercado Pago com isolamento multi-tenant.
- **Loja Virtual Pública (`/marketplace?org=<UUID>`)**: Catálogo online dos produtos habilitados na flag **"Disponibilizar na loja"** (`available_in_store = true`) com estoque disponível.
- **Checkout do Marketplace (`/marketplace/checkout`)**: Fluxo dedicado de finalização de compra com validação de estoque no backend, reserva temporária de produtos e pagamento online direto via **Pix** ou **Boleto Bancário** no Mercado Pago (não gera orçamento em `/orcafacil/quotes`).
- **Área de Pedidos do Cliente (`/marketplace/orders`)**: Acompanhamento de pedidos, QR Code Pix, Boleto, linha do tempo e notificações do consumidor autenticado.

---

## 2. Banco de Dados e Entidades (`00144_complete_marketplace_ecommerce.sql`)

| Tabela | Finalidade |
| :--- | :--- |
| `organization_mercadopago_settings` | Credenciais e configurações do Mercado Pago exclusivas de cada empresa (`organization_id`). |
| `marketplace_orders` | Cabeçalho dos pedidos do Marketplace, separando `payment_status` (financeiro) e `order_status` (operacional). |
| `marketplace_order_items` | Itens do pedido com retrato comercial imutável no momento da compra (código, nome, descrição, quantidade, preço unitário, desconto, subtotal e total). |
| `marketplace_payment_transactions` | Cobranças geradas no Mercado Pago (`mp_payment_id`, QR Code Pix, linha digitável/URL do boleto, validade e resposta bruta). |
| `marketplace_stock_reservations` | Reservas temporárias de estoque para impedir vendas concorrentes acima da quantidade disponível. |
| `marketplace_order_status_history` | Linha do tempo auditável registrando todas as mudanças de status com data, hora e responsável (`customer`, `admin`, `webhook`, `system`). |
| `marketplace_webhook_logs` | Auditoria e controle de idempotência das notificações enviadas pelo Mercado Pago. |
| `marketplace_customer_notifications` | Notificações enviadas ao consumidor sobre cada etapa do pedido. |
| `inventory_movements` | Histórico oficial de movimentações do estoque, vinculado ao pedido por `marketplace_order_id`. |

---

## 3. Fluxo de Checkout e Integração com Mercado Pago

1. **Validação de Estoque e Preços no Backend**: A RPC `public_marketplace_validate_cart` e `public_marketplace_create_checkout_order` bloqueiam as linhas dos produtos (`FOR UPDATE`), descontam reservas ativas e recalculam todos os preços diretamente a partir de `inventory_items` (nunca confiando em valores enviados pelo navegador).
2. **Reserva Temporária de Estoque**: Ao criar o pedido com status `awaiting_payment`, o sistema reserva as quantidades solicitadas em `marketplace_stock_reservations` (30 minutos para Pix, 3 dias para Boleto).
3. **Geração da Cobrança (`POST /api/mercadopago/marketplace-create-payment`)**:
   - Busca as credenciais da empresa em `organization_mercadopago_settings`.
   - Envia a cobrança para `https://api.mercadopago.com/v1/payments` com `X-Idempotency-Key` e `external_reference = "<organization_id>:<order_id>"`.
   - Retorna o QR Code e código Pix Copia e Cola (para Pix) ou a URL e linha digitável (para Boleto).
4. **Confirmação Automática via Webhook (`POST /api/mercadopago/marketplace-webhook`)**:
   - Identifica a empresa responsável pela transação.
   - Valida a assinatura `x-signature` (HMAC-SHA256) quando `webhook_secret` está configurado.
   - Consulta a transação diretamente em `GET https://api.mercadopago.com/v1/payments/{id}` com o token da empresa.
   - Executa a RPC transacional e idempotente `process_marketplace_payment_webhook`.

---

## 4. Movimentações de Estoque e Controle de Status

- **Status do Pagamento (`payment_status`)**: `pending`, `in_process`, `approved`, `rejected`, `cancelled`, `expired`, `refunded`, `in_dispute`.
- **Status Operacional do Pedido (`order_status`)**:
  1. `awaiting_payment` (Aguardando pagamento)
  2. `payment_confirmed` (Pagamento confirmado)
  3. `in_separation` (Em separação)
  4. `ready_for_pickup` (Pronto para retirada)
  5. `shipped` (Enviado)
  6. `completed` (Concluído)
  7. `cancelled` (Cancelado)
- **Regra de Transição**: Um pedido jamais pode avançar para `in_separation`, `ready_for_pickup`, `shipped` ou `completed` enquanto `payment_status` não for `approved`.
- **Baixa de Estoque**: Ocorre exclusivamente na aprovação do pagamento (`stock_deducted = true`), utilizando o mecanismo oficial de movimentação (`jb.inventory_movement = 'on'` e inserção em `inventory_movements` com origem `Venda Marketplace - Pedido #...`).
- **Cancelamento e Estorno (`POST /api/mercadopago/marketplace-cancel-refund`)**:
  - Se o pagamento estava pendente/expirado: cancela a cobrança no Mercado Pago e libera a reserva de estoque.
  - Se o pagamento já estava aprovado: solicita o estorno oficial (`POST /v1/payments/{id}/refunds`) no Mercado Pago e, após confirmado, devolve os itens ao estoque uma única vez (`stock_restored = true`) registrando a movimentação de entrada/devolução.

---

## 5. Variáveis de Ambiente e Como Executar os Testes

### Variáveis de Ambiente
- `VITE_SUPABASE_URL` / `SUPABASE_URL`: URL do projeto Supabase.
- `VITE_SUPABASE_ANON_KEY`: Chave anônima pública do Supabase.
- `SUPABASE_SERVICE_ROLE_KEY`: Chave service role utilizada pelas funções serverless em `/api/mercadopago/*`.

*(Nota: As credenciais do Mercado Pago do Marketplace são configuradas individualmente por cada empresa na tela `/settings/organization` e armazenadas de forma segura na tabela `organization_mercadopago_settings`).*

### Executando os Testes Automatizados
No diretório `orcafacil-platform`, execute:

```bash
npx vitest run src/modules/marketplace
```
