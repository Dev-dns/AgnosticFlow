## Tarea de Jira

AGNOSTIC-

## Qué cambia

-

## Cómo se ha probado

- [ ] La CI pasa (stack completo y pruebas)
- [ ] Pruebas locales que aplican: SQL / `probar_webhook.sh` / `probar_orquestacion.sh` / `probar_pdf.sh`

## Seguridad

- [ ] No hay contraseñas, tokens ni claves en el código ni en los workflows de n8n (van en `.env`)
- [ ] Las consultas SQL usan parámetros (`$1`, `$2`…), nunca texto concatenado
- [ ] Los logs y las alertas no llevan datos personales del cliente
