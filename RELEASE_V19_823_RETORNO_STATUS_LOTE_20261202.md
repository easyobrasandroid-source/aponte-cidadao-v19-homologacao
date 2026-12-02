# V19 etapa 823 — Correção de retorno de status e operações em lote
Data: 02/12/2026

## Problema confirmado
- Na tela de Simonésia, após mudança indevida em massa para "Aguard. material", usuários não conseguiam retornar chamados em execução para "Em programação".
- A matriz de transições do frontend e a RPC `v19_atualizar_status_chamado` proibiam o retorno.
- `alterarStatusLote()` ignorava o status enviado pelos botões e abria um prompt, podendo solicitar uma operação distinta do botão clicado.
- Os botões de "Concluído" e "Aguardando Garantia LED" não devem fazer alterações comuns em lote: esses fluxos requerem validações específicas.

## Escopo da correção
- RPC existente: permite "Em programação" a partir de "Em execução", "Aguard. material"/"Aguardando material" e "Em atraso".
- Mantém **todos** os filtros de perfil, empresa, consórcio, município, autenticação, bloqueio de garantia/conclusão e atualização via trigger de histórico.
- Frontend: mesma matriz de transições, e botões "Em programação"/"Em execução" passam diretamente o status pretendido à rotina em lote; confirmação explicita contagem de elegíveis/ignorados; resumo de resultados e lista de erros.
- Conclusão e Garantia LED continuam no fluxo individual especializado; na seleção em lote os botões mostram aviso e não gravam alterações, evitando efeito inesperado.
- Não altera SLAs, estoque, protocolos, permissões, RLS nem chamados em massa.
- Lote até 100 elegíveis, com RPC já autorizada por chamado. Operação sequencial, falhas reportadas individualmente.

## Verificações
- Todos os scripts inline do index.html passaram no parser JavaScript.
- Ensaio SQL em BEGIN/ROLLBACK no Supabase V19 passou com Master, Consórcio e Empresa, incluindo volta Em execução→Em programação, Aguard. material→Em programação, retorno Em programação→Em execução e registro em histórico.
- Tentativa de Empresa fora do escopo e de reabrir concluído continuaram negadas no banco.
- Migration da função aplicada com sucesso somente no Supabase V19.
- Após a migração, Simonésia permaneceu com 8 em execução, 8 em programação e 1 em garantia LED. Nenhuma alteração de status automática.

## Homologação ainda necessária
- Master e gestor CISCAPARAÓ no navegador: selecionar 8 chamados → Em programação → confirmar e conferir resultados.
- Abrir drawer de chamado em execução e clicar Programado; verificar aba Histórico.
- Testar empresa Vagalume dentro do escopo e perfis não autorizados; garantir bloqueio de concluídos/garantia.
- Verificar edição de status não altera consumo/estoque nem SLA.
