# V19 etapa 825 — status de garantia e retorno seguro

Data: 02/12/2026.

## Auditoria
- Não existem chamados com status `Aguard. material` ou `Aguardando material`; nenhum registro precisa ser convertido.
- 19 chamados de Garantia LED no banco (incluindo 1 arquivado e 17 de Simonésia); 17 não arquivados sem planejamento nem consumo (potencialmente elegíveis ao retorno).
- `Aguardando Garantia LED` pausa o SLA e mantém triagem; é um fluxo próprio, diferente de um status comum.
- Há uma rota Master legada de retorno que não verificava materiais; ela foi protegida.

## Implementação
- Status comum `Aguard. material` deixa de ser um destino aceito pela RPC `v19_atualizar_status_chamado`. Nenhum chamado novo pode entrar nesse status através dela.
- Na trilha de andamento do chamado, a etapa 4 agora é `Garantia LED` e abre o modal existente de encaminhamento (exige tipo de defeito e confirmação, usa RPC de garantia). Não cria movimentações sem autorização.
- Nova RPC `v19_retornar_garantia_sem_materiais`: Master, Consórcio e Empresa no próprio escopo; recebe `Recebido`, `Em programação` ou `Em execução`; verifica versão atual, status, empresa/município, arquivamento, conclusão e estoque.
- Existência de qualquer linha em `v19_garantia_planejamentos` ou `v19_garantia_consumos_chamados` impede retorno, mesmo com consumo devolvido; não altera saldos.
- O retorno recalcula o tempo efetivo da pausa e acumula em `sla_pausa_acumulada_segundos`; limpa somente o estado ativo da triagem da garantia, preservando histórico.
- RPC antiga `v19_gerenciar_garantia_master`, caminho 'retomar', também passou a bloquear se houver material planejado/consumido.
- Frontend: novo botão `Corrigir status` para perfis autorizados; retorno individual e em lote até `Recebido`. Cada chamado em lote usa a RPC correta, respeitando limites e relatando falhas.

## Testes
- SQL em BEGIN/ROLLBACK: retorno a Recebido (Master), Em programação (Consórcio), Em execução (Empresa), histórico automático e status comum Em programação→Recebido.
- SQL em BEGIN/ROLLBACK: status antigo Aguard. material não pode ser criado; planejamento de material fictício impede retorno tanto pela nova RPC quanto pela rota antiga do Master. Testes inteiramente revertidos.
- Validação de sintaxe dos scripts inline do index.html: aprovada.
- Migration V19 aplicada com sucesso; RPC somente autenticado; anon sem execute.
- Totais do banco após aplicação: 239 chamados, 19 em Garantia LED, 0 em Aguard. material e 17 em Garantia LED no município de Simonésia. Nenhum chamado real alterado pela migração.
- Antes da publicação: homologação funcional em navegador por perfis Master, Consórcio, Empresa e mobile; testar um chamado em garantia sem material e um chamado com planejamento para validar mensagem de bloqueio.

## Limites operacionais
- Não converte automaticamente garantias existentes nem muda seus status; o usuário escolherá os chamados.
- Não há migração de status legado porque a auditoria encontrou zero registros.
- O botão coletivo de encaminhar Garantia LED continua avisando que a triagem é individual, por exigir defeito técnico e eventual planejamento, evitando a repetição de encaminhamentos em massa por engano.
