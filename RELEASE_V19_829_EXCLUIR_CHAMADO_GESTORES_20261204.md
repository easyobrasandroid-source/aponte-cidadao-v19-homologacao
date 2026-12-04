# V19 Etapa 829 — Excluir chamado no drawer: somente Master e gestores principais

Data: 04/12/2026.

## Demanda
Disponibilizar na ficha lateral de cada chamado o botão **Excluir chamado** para:
- Master;
- CISCAPARAÓ — conta principal Gestor Ciscaparaó - IP (UUID 3425ea1a-e9cc-4709-a225-561b4de4bdd8);
- CISVERDE — conta principal Gestor Cisverde (UUID 01b267a0-f0c2-471f-a171-3c50fcb59111).

Não conceder a empresas, prefeitura, garantia ou outros logins de consórcio (incluindo pesquisa de satisfação) autorização de excluir chamados de terceiros.

## Semântica segura
- **Excluir chamado** no drawer = arquivamento REVERSÍVEL, usando `v19_gerenciar_arquivamento` já existente. O chamado sai das listagens, mapas e relatórios operacionais; fica em **Chamados excluídos** e pode ser restaurado.
- Exige motivo (3 a 500 caracteres) e confirmação explícita. Preserva IDs, protocolos, movimentações, estoque, fotos e histórico; a RPC registra auditoria.
- **Exclusão definitiva** (remoção física, estornos auditados de estoque e limpeza de anexos) permanece exclusivamente no fluxo Master `v19-exclusao-definitiva`, a partir de chamado arquivado. Nenhuma permissão permanente foi ampliada.
- Consórcio principal pode arquivar qualquer chamado pertencente ao seu próprio consórcio, independentemente do autor, inclusive abertura pública. Não consegue operar sobre o outro consórcio.
- Logins não principais de Consórcio e Empresa conservam APENAS a permissão anterior de arquivar/restaurar seus próprios chamados. Prefeituras/Garantia continuam sem acesso.
- Para Master e contas principais, o texto do botão no rodapé do drawer passa a '🗑 Excluir chamado'. Para outros autores elegíveis permanece '🗃 Arquivar chamado'.
- Nenhuma outra regra de chamada, SLA, estoque, garantia LED, conclusão ou emissão de protocolo foi alterada.

## Implementação
- Migração SQL `62_exclusao_visual_gestores_principais_etapa829.sql`: amplia somente o teste de escopo da RPC de arquivamento com IDs/consórcios específicos, mantendo o restante da função integral.
- `v19-operacoes-novas.js`: testes locais de perfil e escopo, rótulo e confirmação contextualizados; mesma RPC autenticada existente.
- `index.html`: incrementa exclusivamente a versão de cache do JS `v19-operacoes-novas.js` para mobile/desktop.

## Homologação
- Teste transacional SQL com ROLLBACK: contas principais de ambos os consórcios arquivaram chamados de outros autores com histórico e efeito no registro; usuário secundário CISCAPARAÓ foi negado; gestor CISVERDE não pôde atuar no CISCAPARAÓ.
- Teste isolado JavaScript: 9 cenários (Master, principais, perfil secundário com/sem autoria, Empresa com/sem autoria, Prefeitura, consórcio cruzado) passaram.
- Todos os 29 scripts inline de index.html continuam válidos.
- Migração aplicada ao Supabase V19 com sucesso. Após aplicação: 337 chamados no banco, 2 arquivados, 0 protocolos sem número. Nenhum chamado existente foi arquivado por esta atualização.
- A RPC mantém EXECUTE restrito a autenticados (anon=false) e aplica as permissões por usuário no servidor.

## Teste visual pendente
Entrar como Master e Gestor Ciscaparaó - IP ou Gestor Cisverde; abrir chamado de terceiro no próprio consórcio e conferir botão 'Excluir chamado' no rodapé da ficha. A operação exige motivo e confirmação e muda realmente o estado para arquivado; primeiro conferir presença do botão sem confirmar exclusão. Conferir que login Pesquisa de Satisfação, Empresa e Prefeitura não veem esse botão. Refresh da página pode ser necessário após implantação do frontend.
