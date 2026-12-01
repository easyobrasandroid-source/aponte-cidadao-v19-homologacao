# V19 Etapa 822 — Migração dos protocolos históricos para formato numérico

Data: 01/12/2026

## Escopo
- Atualizar SOMENTE a coluna auxiliar `chamados.protocolo_numerico` para chamados que ainda não tinham número.
- Data = `created_at` original no fuso `America/Sao_Paulo`; sequência `00001` até `99999` por dia, compartilhada por CISVERDE e CISCAPARAÓ.
- Empates são resolvidos por `created_at, id`; reservas existentes e contadores são respeitados, sem reutilizar números.
- `protocolo`, `protocolo_curto`, UUIDs, fotos, estoques, auditorias, arquivamentos e demais colunas não mudam.
- Migração transacional: bloqueio breve de concorrência; proteção de arquivados temporariamente suspensa **somente dentro da transação com lock exclusivo**, reativada antes do commit; erro reverte tudo.
- Comparação por checksum de todas as colunas, exceto `protocolo_numerico`, dentro da transação; rejeita alterações não esperadas.
- Counters diários são atualizados com os maiores sufixos, garantindo continuidade para novos chamados.

## Homologação
- Ensaio com ROLLBACK passou, deixando os 207 chamados intactos, 0 novos aliases, 0 registros no contador e a guarda de arquivados ativa.
- Aplicação definitiva da migration `v19_822_backfill_protocolos_numericos_historicos` no Supabase **V19**: sucesso.
- Resultado: 207 chamados, 207 protocolos numéricos distintos, 207 legados e 207 curtos preservados; 0 sem número; 0 datas incorretas.
- Dois chamados arquivados permaneceram arquivados; trigger de guarda ativo após commit.
- Sete dias numerados: 24/11 (28), 25/11 (23), 26/11 (89), 27/11 (24), 28/11 (3), 30/11 (22), 01/12 (18).
- Todos os contadores diários coincidem com os maiores sufixos das datas; 3 relações de reincidência continuam visíveis com numeração nova, `security_invoker=true`.
- Nenhuma alteração de frontend, função pública ou SLA nesta etapa.

## Importante
- Os códigos antigos permanecem válidos como identificadores alternativos. Os novos são aliases auxiliares.
- O frontend da etapa 821 já prefere `protocolo_numerico`, e a consulta pública passou a aceitar o formato de 13 dígitos, sujeita às permissões existentes.
- Conferir manualmente no site: lista, Dashboard, ficha PDF, estoque, chamados arquivados e consulta pública para protocolos públicos antigos.
