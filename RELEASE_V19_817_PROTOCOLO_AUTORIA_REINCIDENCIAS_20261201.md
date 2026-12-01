# V19 — Etapa 817 — Protocolo curto, arquivamento por autoria e reincidências
Data: 01/12/2026

## Contrato de migração segura
- Exclusivamente V19, branch de homologação dedicada. V18 não é modificada.
- 203 chamados na primeira verificação; 204 durante a revisão (usuários podem continuar criando), todos com `protocolo` legado único (37 caracteres). Migrar SEM UPDATE/DELETE em `chamados`.
- Coluna calculada e somente leitura `protocolo_curto`, UNIQUE, modelo `CV26-4983A8D70ACD` / `CP26-4BBCA87D2001`: consórcio, ano de abertura UTC, 12 caracteres do UUID. 17 caracteres. O `protocolo` original permanece intacto, é a fonte interna de RPCs, fotos, histórico, movimentações e auditoria. Sem alterar UUIDs ou Foreign Keys.
- Na consulta pública manter antigo `V19P-...` e novo código curto com o mesmo escopo, portal ativo, limitação de consultas e sem informações pessoais. A Edge publica código curto para nova abertura **após** gravação e foto com protocolo original; fotografia continua usando código longo.
- `v19_gerenciar_arquivamento`: Master pode qualquer chamado; Consórcio/Empresa só quando `aberto_por_usuario_id=usuario.id` do JWT atual, no próprio escopo, empresa também igual à empresa atribuída. Mesma regra para restaurar. Chamado público sem autor interno somente Master. Permissões verificadas no banco, não só frontend.
- View `v19_reincidencias` `security_invoker=true` cruza apenas chamados que usuário já pode consultar via RLS, mesmo consórcio e município, bairro e endereço normalizados, anterior concluído com `completed_at < created_at` do novo. Duração é `floor(intervalo/24h)` (0 exibido como "menos de 1 dia"). Para endereço sem número válido, zero, S/N: exigir par de coordenadas próximas, evitando falso positivo.
- Reincidências não são gravadas nas observações do usuário; apenas indicador computado sob consulta, colorido discreto, histórico com links via UUID e quadro gerencial. Chamados arquivados anteriores podem ser vistos em modal somente leitura se perfil tiver permissão de SELECT via RLS.
- Apenas chamadas novas ou existentes ainda existentes; apagamentos definitivos não são recriados nem inferidos sem dados.

## Testes concluídos, todos em transações ROLLBACK
1. Nova coluna: códigos com 17 caracteres, 203 distintos sem colisão; legado 37 caracteres intacto. Migração DDL completa também passou.
2. `consultar_protocolo`: consulta do mesmo chamado público com código novo e antigo retorna mesmo status, retorno conserva o código consultado; outro consórcio não encontra.
3. RLS da view: gestor IP do CISCAPARAÓ não enxerga reincidências do CISVERDE.
4. Reincidência real: Carangola, Praça Coronel Maximiano nº 46, retornou ocorrências após conclusão; cinco ocorrências em BR-262 `nº 0` sem GPS não viraram reincidência.
5. Arquivamento real em transação de teste: funcionário Andre da mesma empresa recusado; gestor não autor recusado; autor Angelo arquivou; colega não restaurou; Master restaurou; ROLLBACK restaurou íntegro.
6. Frontend: 9 scripts JS e HTML parseados; geração CV/CP e mapeamento ao legado conferidos; os quatro perfis receberam permissões esperadas no simulador.
7. Edge Function V19 tem `verify_jwt=false` antes da alteração (necessário ao portal público), mantendo Turnstile, service_role, rate-limiter, CORS e fluxo de foto. Preservar esse setting no deploy.

## Arquivos
- `sql/v19/53_protocolo_curto_arquivamento_autoria_reincidencias_etapa817.sql`
- `supabase/functions/v19-abrir-chamado/index.ts`
- `index.html`
- `v19-operacoes-novas.js`
- `v19-chamado-edicao.js`, `v19-chamado-estoque.js`, `v19-config.js`, `v19-assumir.js`, `v19-designacao.js`, `v19-garantia-chamados.js`, `v19.js`

## Verificação posterior
- Após aplicar SQL, confirmar contagens operacionais, saldo de garantia e estoque, UUIDs, códigos únicos, legado preservado, consulta e RLS.
- Integrar frontend por PR; invalidar versão de cache dos scripts alterados.
- Deploy Edge pelo Supabase com `verify_jwt=false`, conferir versão e status.
- Testar no site: chamada antiga/nova, busca por código curto ou antigo, abertura pública com foto (quando autorizada), empresa autora vs outro funcionário, Master, lista arquivada, dashboard e links de reincidência.
- Não usar chamados reais para teste de arquivamento ou consumo; testes de mutação devem permanecer em ROLLBACK.

## Cuidados
- A migração não renomeia protocolo nem reescreve histórico; impossibilita quebra de vínculos e mantém caminho de reversão por exibição.
- Códigos curtos são identificadores auxiliares; a segurança pública depende também de escopo e rate limit da Edge existente.
- Evitar chamar `UPDATE` diretamente em dados legados.
