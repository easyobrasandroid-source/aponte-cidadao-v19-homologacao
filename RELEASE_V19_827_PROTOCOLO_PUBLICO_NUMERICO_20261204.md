# V19 Etapa 827 — protocolo numérico na confirmação do portal público

Data: 04/12/2026.

## Falha identificada
- O portal público mostrou `CP26-30F2C8DCBD9E` após abrir chamado em Mutum no CISCAPARAÓ.
- No banco, o mesmo chamado já estava numerado como `0412202600007`.
- A Edge Function v27 dependia de uma segunda consulta REST após a abertura para obter `protocolo_numerico`; quando indisponível, apresentava o alias antigo. Foi reproduzida a inconsistência pela análise da lógica e dos dados, sem atribuir a causa ao cache/mobile.
- O frontend público utiliza diretamente o retorno da Edge tanto em desktop quanto em mobile.

## Correção mínima
- RPC privada `v19_criar_chamado_publico_privado` passa a incluir `protocolo_numerico` no JSON do ramo de criação e do ramo de idempotência/reenvio, sem alterar a chave `protocolo` legada, utilizada para fotos e rastreamento interno.
- `INSERT ... RETURNING` captura o protocolo atribuído pelo trigger atual, na mesma transação.
- Edge Function `v19-abrir-chamado` primeiro usa `created.data.protocolo_numerico` validado (13 dígitos). Mantém consulta REST antiga apenas como compatibilidade quando a RPC ainda não trouxer o alias, e mantém fallback anterior para falhas excepcionais.
- Nenhuma mudança no `index.html`: a tela `proto-confirmado` já mostra o valor `resultado.protocolo` devolvido pela Edge. A correção vale para todos os tamanhos de tela, consórcios e municípios.

## Auditoria
- Código da Edge v27 publicado era idêntico ao GitHub main antes da correção.
- Migração SQL em transação `BEGIN ... ROLLBACK` compilou, sem alterações.
- Migração `v19_827_protocolo_numerico_retorno_publico` aplicada com sucesso somente no Supabase V19.
- Edge v28 ACTIVE, `verify_jwt=false` (igual à versão anterior), e código contém seleção direta do alias.
- RPC pós-deploy contém alias numérico tanto em chamada nova quanto repetida por idempotência.
- O registro de exemplo `CP26-30F2C8DCBD9E` ainda está vinculado ao `0412202600007`.
- Sem mudança de estoque, SLA, status, RLS, permissões, protocolos históricos ou fotos.

## Homologação pendente
Abrir um chamado novo de teste no portal público, em mobile e/ou desktop, e verificar se a confirmação traz o formato `DDMMAAAA00001` (13 dígitos), e se é consultável pelo novo código. Evitar enviar diversas vezes por causa de limites de proteção e possíveis duplicações.
