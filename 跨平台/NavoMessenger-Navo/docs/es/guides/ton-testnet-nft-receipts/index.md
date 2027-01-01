---
layout: "product"
nav_exclude: true
lang: "es"
permalink: "/es/guides/ton-testnet-nft-receipts/"
view: "earnings"
kind: "guide"
title: "Red de prueba de TON · Cómo comprobar ingresos por creación, reventa y devoluciones"
short: "Ingresos"
description: "Red de prueba de TON · El reparto de una acuñación inicial difiere del de una reventa."
steps:
  - "Identifica la operación y el número en el historial."
  - "Compara los destinatarios del recibo con las entradas de la cartera."
  - "Separa anticipo, devolución y comisión, incluso si dos funciones usan la misma dirección."
question: "¿Por qué el saldo cambió en otra cantidad?"
tip: "Verifica todos los movimientos de ese pedido, incluidas las comisiones."
example: "En una reventa por 40 TON de prueba, el contrato asigna 38 al vendedor, 1 al creador y 1 a la plataforma. Comprueba cada abono en su recibo. La devolución del anticipo al comprador se registra aparte."
published_on: "2026-12-31"
last_modified_at: "2026-12-31"
buttons:
  - "Seller received"
  - "Royalty received"
  - "Execution refund received"
web_labels: true
verify: true
---
