# V19 etapa 821 — Protocolo numérico global
Data: 01/12/2026

## Regra
- Novo protocolo visível: `DDMMYYYYNNNNN` (13 dígitos); data de abertura no fuso America/Sao_Paulo.
- Contador transacional global por data, compartilhado por CISVERDE e CISCAPARAÓ, reinicia no dia seguinte.
- Sequência de 00001 até 99999; número é gerado exclusivamente no trigger BEFORE INSERT, usando INSERT ... ON CONFLICT ... UPDATE com bloqueio transacional.
- Preservar sempre UUID, `protocolo` legado (V19I/V19P) e `protocolo_curto` (CV/CP). Novos códigos são aliases; arquivos, fotos, históricos, estoque, auditoria e SLAs continuam nas chaves antigas.
- 207 chamados históricos mantêm protocolo atual; `protocolo_numerico` nulo para registros anteriores, sem retroação.
- Consulta pública aceita o número novo e códigos públicos antigos; a função mantém Turnstile, rate limit, verificação do consórcio e acesso somente ao estado mínimo.
- Dados do portal público continuam com protocolo original na gravação de fotos. Número retorna somente após gravação.
- A view de reincidência permanece `security_invoker=true` e com janela de 30 dias.

## Testes
- Migração SQL aplicada somente no projeto Supabase V19 homologação.
- 207 chamados antigos intactos, índices legados preservados.
- Transação ROLLBACK de duas aberturas, uma por consórcio: sequência global consecutiva, formato 13 dígitos e data local corretos.
- Validação sintática dos scripts frontend modificados e dos scripts inline em index.html.
- Edge Function v19-abrir-chamado implantada como versão 27 preservando verify_jwt=false; nenhuma mudança em validação Turnstile e rate-limit.
- Não foram criados chamados fictícios permanentes.

## Verificações manuais pendentes
- Nova abertura interna nos dois consórcios e confirmação do protocolo na lista, resumo, exportações, impressões e Estoque.
- Nova abertura pública com foto e consulta de status por número novo e antigo.
- Arquivamento, vinculação de materiais, garantia, identificação de reincidência, consultas antigas.
- Concorrência simultânea via navegadores (garantia de unicidade já aplicada no banco).
- Confirmar CDN/cache do domínio e a publicação da branch principal.

## Reversão
- Frontend: restaurar o commit anterior em GitHub; protocolos UUID/curtos continuam acessíveis.
- Edge: implantar a versão 26 se necessário, mantendo verify_jwt=false.
- Banco: o alias numérico pode permanecer inofensivo sem afetar os relacionamentos; evitar drop de coluna/dados antes de auditoria.
