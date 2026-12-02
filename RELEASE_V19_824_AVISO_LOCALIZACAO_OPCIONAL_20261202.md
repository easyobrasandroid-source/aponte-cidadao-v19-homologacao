# V19 — Etapa 824: localização opcional no cadastro interno

## Objetivo
Manter a abertura de chamados funcionando normalmente mesmo quando GPS e localização por endereço não retornarem coordenadas.

## Alteração exclusivamente visual — `index.html`
- Após validações habituais e tentativa de geocodificação, se não houver latitude/longitude, mostrar aviso inline `Localização não confirmada`.
- Opções `Confirmar no minimapa` e `Registrar mesmo assim` com `type=button`.
- `Registrar mesmo assim` utiliza a RPC atual `v19_criar_chamado_interno_com_solicitante` e envia as coordenadas nulas, `loc_src=manual`. Não repete a busca de endereço ao confirmar essa escolha.
- Chave de verificação impede reutilizar a escolha `Registrar mesmo assim` caso município, bairro, rua ou número tenham sido alterados depois do aviso.
- `Confirmar no minimapa` reutiliza o Leaflet existente, sem marcar local fictício. Apenas navega a partir de ponto de referência do município (se houver) ou da visão regional já utilizada no mapa atual; o usuário precisa clicar no mapa para indicar o ponto e confirmar manualmente.
- Preserva `mostrarMinimap()` com coordenadas conhecido (autocomplete e portal público), mantendo marcador selecionável/arrastável.
- Nenhum backend, banco, RLS, fotos, SLA, permissões ou registros históricos alterados.

## Verificações técnicas
- Sintaxe de todos os scripts inline: aprovada.
- Teste em sandbox de JavaScript: primeira tentativa sem coordenadas exibe aviso, retorna botão a estado ativo e não aciona RPC; confirmação explícita registra via RPC uma vez com coordenadas nulas e sem uma segunda consulta de geocodificação.
- Teste em sandbox Leaflet simulado: modo manual inicia sem marcador e sem coordenadas, bloqueia confirmar antes de clique; clique seleciona, confirmar registra ponto; modo normal pré-existente com coordenadas continua com marcador.
- Pendência: teste manual com perfis Master/Consórcio/Empresa/Prefeitura e rede sem GPS; visualização em dispositivos móveis.

## Operação
O usuário pode prosseguir normalmente sem localizar o endereço. O mapa continuará mostrando apenas os chamados com coordenadas confirmadas. Esta etapa não recupera coordenadas antigas automaticamente.
