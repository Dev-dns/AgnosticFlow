# Política de seguridad

## Cómo avisar de una vulnerabilidad

No abras un issue público. Usa **Security → Report a vulnerability** en este
repositorio (avisos privados de GitHub). Respondemos en menos de 7 días.

## Cómo protegemos el repositorio

- `main` está protegida: todo entra por pull request, con la CI en verde y
  sin force-push ni borrado de la rama.
- CodeQL analiza el código en cada PR y cada semana.
- Dependabot avisa de dependencias vulnerables y abre PRs para actualizarlas.
- La revisión de dependencias bloquea los PRs que añaden paquetes con
  vulnerabilidades altas o críticas.
- El escaneo de secretos de GitHub con protección en el push rechaza los
  commits que llevan claves o tokens.
- Los secretos reales solo están en `.env`, que no se sube al repositorio
  (`.env.example` lleva valores de ejemplo).
