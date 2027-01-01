---
layout: "product"
nav_exclude: true
lang: "es"
permalink: "/es/guides/navo-ai-privacy/"
view: "privacy"
kind: "guide"
title: "Qué recibe el proveedor de IA y cómo pausar las consultas en Navo"
short: "Privacidad de la IA"
description: "El destino depende del modelo de cada tarea. Una sugerencia puede generar una consulta aunque no envíes la respuesta."
steps:
  - "Revisa el modelo de cada tarea en los ajustes de Telegram del asistente. Un resumen puede enviar fragmentos. Al pulsar «AI draft» puede enviarse el mensaje original antes de que veas el borrador."
  - "Elige el modo manual para dejar de responder en un solo chat. Al pausar las solicitudes de IA también se paran los mensajes fijos, aunque no usan un modelo. Revisa aparte los servicios de traducción."
  - "Comprueba historial, memoria, registros de diagnóstico y opciones de conservación del proveedor."
question: "¿Borrar un registro retira la petición?"
tip: "No. Consulta las opciones del proveedor. Algunas configuraciones anteriores usan NVIDIA u Ollama."
example: "Si el resumen incluye mensajes con borrado automático, Navo omite el registro de IA y la caché de resultados. Volver a generarlo puede consumir más cuota. El proveedor aplica sus propios plazos de conservación."
message_scope: true
published_on: "2026-12-21"
last_modified_at: "2026-12-31"
buttons:
  - "Pause AI requests"
  - "Reply device"
---
