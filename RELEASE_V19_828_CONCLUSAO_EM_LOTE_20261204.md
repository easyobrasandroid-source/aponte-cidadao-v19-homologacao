# V19 Etapa 828 — Conclusão múltipla segura (04/12/2026)

## Solicitação
Na tela Chamados, usuário da Empresa Construrede (CISCAPARAÓ) selecionou um chamado comum em execução de Mutum e pressionou "Concluído", mas recebeu "Conclusão e Garantia LED exigem o fluxo individual". O objetivo é permitir concluir 1 ou mais chamados selecionados, inclusive lote, para todos os perfis já autorizados: Master, Consórcio, Empresa e Garantia (apenas em chamados de Garantia LED). Prefeitura permanece sem permissão de alterar status.

## Causa
O `index.html` tratava `Concluído` e encaminhamento para `Aguardando Garantia LED` juntos no mesmo bloqueio; o servidor já oferece `v19_atualizar_status_chamado` com conclusão comum auditada. Encaminhar à Garantia LED continua individual por exigir defeito/triagem.

## Implementação
- `index.html`: botão Concluído chama `v19ConcluirSelecionados`; confirmação explícita; até 100 chamados elegíveis; filtros por perfil; processamento **um por um** pela RPC; contagem de êxitos, falhas e selecionados sem permissão; sucesso retira da seleção; falha permanece selecionada; alerta mostra protocolo e motivo; protege contra clique duplo e concorrência.
- Para chamados comuns, usa **a mesma** `v19_atualizar_status_chamado` da conclusão individual, sem alteração no banco.
- Para chamados em Garantia LED, cria RPC isolada `v19_concluir_garantia_lote_sem_materiais(uuid,timestamptz)`, que confere autenticação, perfil ativo único, consórcio, atribuição/município da Empresa, versão, status, não arquivado, não concluído e pausa SLA. Exige **zero** planejamentos e **zero** consumos vinculados à garantia.
- Sem materiais vinculados, essa RPC chama os **mesmos fluxos existentes**: Master `v19_gerenciar_garantia_master` (concluir), Empresa `v19_concluir_garantia`, Consórcio e Garantia `v19_concluir_garantia_com_consumo` com lista vazia. Todo histórico é preservado; nenhuma baixa de estoque é simulada.
- Se houver materiais planejados ou consumidos, a conclusão do chamado em garantia **permanece individual**, para revisar/registrar o consumo real. Os outros chamados selecionados podem ser concluídos.
- A nova RPC foi incluída expressamente no `V19_WRITABLE_RPCS` para evitar o erro anterior de "Gravação direta desabilitada"; tentativas de escrita direta continuam bloqueadas.
- Encaminhamento para Garantia LED continua individual. Nada mudou em estoque, status existentes, SLA, RLS, protocolos e regras de outros botões. Nenhum chamado existente foi alterado automaticamente.

## Testes
- Teste SQL na mesma transação `BEGIN ... ROLLBACK`: Master, Consórcio, Empresa e Garantia concluíram individualmente chamados em Garantia LED sem materiais; histórico por trigger registrado; tentativa de empresa de outro consórcio bloqueada; planejamento fictício de material bloqueou conclusão e foi revertido.
- Migração `v19_828_conclusao_em_lote_sem_materiais` aplicada no Supabase **V19** com sucesso.
- SQL pós-aplicação: acesso EXECUTE concedido a `authenticated`, negado a `anon`.
- Frontend: sintaxe de 29 scripts inline validada. Teste isolado do próprio handler com lote misto: 2 concluídos, 1 bloqueado por materiais e 1 inelegível; RPC correta por tipo; selecionados com falha permaneceram; locks de interface liberados.
- Estado consultado no banco pós-migração: 336 chamados, 20 em Garantia LED (18 ativos sem materiais), 1 planejamento, 1 consumo; nenhum dado real alterado pela migração.

## Homologação pendente
- No domínio e no mobile, testar com Empresa Construrede em Mutum: selecionar um chamado comum `Em execução` e clicar Concluído; após confirmar, conferir status e histórico.
- Repetir com 2 ou mais chamados comuns, mistos e com garantia sem materiais, nos perfis autorizados, verificando permissões. Confirmar que Garantia LED (encaminhamento) continua individual e que itens com materiais exigem conclusão individual.
- GitHub main não confirma automaticamente a atualização do domínio. Verificar cache/publicação do `index.html`.
