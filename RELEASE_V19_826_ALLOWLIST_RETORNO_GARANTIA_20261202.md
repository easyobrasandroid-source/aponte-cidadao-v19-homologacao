# V19 Etapa 826 — Correção do bloqueio da função segura de retorno da Garantia LED

Data: 02/12/2026.

## Erro reproduzido
Ao selecionar chamados em Garantia LED e clicar `Recebido` em lote, o frontend mostrava:
`Gravacao direta desabilitada na V19: este fluxo depende de RPC homologada.`

A origem é a verificação `V19_WRITABLE_RPCS` no `index.html`; a etapa 825 criou e passou a chamar `v19_retornar_garantia_sem_materiais`, mas não adicionou seu nome na lista de RPCs permitidas. O bloqueio ocorre no navegador, **antes de qualquer chamada SQL**. Não depende de materiais nem é evidência de cache.

## Correção pontual
- Adiciona apenas `v19_retornar_garantia_sem_materiais` em `V19_WRITABLE_RPCS`.
- Mantém bloqueio padrão de UPDATE, DELETE, PATCH ou POST direto nas tabelas.
- Nenhuma mudança no Supabase, histórico, estoque, SLA, autorização por perfil ou dados existentes.

## Verificação
- Sintaxe de todos os scripts inline passou.
- Smoke test isolado de `sbFetch`: POST para RPC autorizada passou; PATCH de tabela `chamados` permaneceu bloqueado.
- Usuário deve recarregar a página para receber `index.html` novo e testar a operação em perfis Consórcio/Empresa. Teste com navegador autenticado ainda pendente.

## Diagnóstico
Os protocolos 0112202600039 e 0112202600040 apresentados no print não foram atualizados pelo erro de frontend.
