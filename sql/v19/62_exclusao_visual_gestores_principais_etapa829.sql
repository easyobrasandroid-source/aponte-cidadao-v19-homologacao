-- V19 etapa 829: 'Excluir chamado' na ficha usa arquivamento reversivel.
-- Master e somente as duas contas principais podem arquivar qualquer chamado
-- do proprio consorcio. Demais usuarios conservam regras anteriores de autoria.
-- NENHUMA alteracao em exclusao definitiva/estoque/RLS/arquivos historicos.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='60s';
CREATE OR REPLACE FUNCTION public.v19_gerenciar_arquivamento(p_chamado_id uuid, p_acao text, p_atualizado_em timestamp with time zone, p_motivo text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_user public.usuarios%ROWTYPE;
  v_c public.chamados%ROWTYPE;
  v_now timestamptz := clock_timestamp();
BEGIN
  IF (select auth.uid()) IS NULL THEN RAISE EXCEPTION 'NAO_AUTENTICADO'; END IF;
  SELECT * INTO v_user FROM public.usuarios
    WHERE auth_user_id=auth.uid() AND status='ativo' LIMIT 1;
  IF NOT FOUND OR v_user.perfil NOT IN ('master','consorcio','empresa') THEN
    RAISE EXCEPTION 'PERFIL_NAO_AUTORIZADO';
  END IF;
  IF p_acao NOT IN ('arquivar','restaurar') OR p_chamado_id IS NULL OR p_atualizado_em IS NULL THEN
    RAISE EXCEPTION 'PARAMETROS_INVALIDOS';
  END IF;
  SELECT * INTO v_c FROM public.chamados WHERE id=p_chamado_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'CHAMADO_NAO_ENCONTRADO'; END IF;
  -- Somente o autor deste login pode arquivar/restaurar; Master mantido.
  -- Empresa atribuida por terceiros nao se torna autora.
  IF NOT (
    v_user.perfil='master' OR
    -- Gestores PRINCIPAIS: podem excluir (arquivar reversivelmente)
    -- qualquer chamado do PROPRIO consorcio, independentemente do autor.
    -- Autorizar exclusivamente os UUIDs das duas contas verificadas no V19.
    (v_user.perfil='consorcio' AND
      (
        (v_user.id='3425ea1a-e9cc-4709-a225-561b4de4bdd8'::uuid
         AND v_user.consorcio_id='8fb9ffc2-9b36-43d2-8809-c6f26a943db3'::uuid)
        OR
        (v_user.id='01b267a0-f0c2-471f-a171-3c50fcb59111'::uuid
         AND v_user.consorcio_id='73cc692f-d184-488c-b289-b73f774a303d'::uuid)
      )
      AND v_user.consorcio_id=v_c.consorcio_id
    ) OR
    -- Demais perfis mantem SOMENTE o arquivamento de chamados que criaram.
    (v_user.perfil IN ('consorcio','empresa')
      AND v_user.consorcio_id=v_c.consorcio_id
      AND v_c.aberto_por_usuario_id IS NOT NULL
      AND v_c.aberto_por_usuario_id=v_user.id
      AND (v_user.perfil='consorcio' OR
        (v_user.empresa_id IS NOT NULL AND v_user.empresa_id=v_c.empresa_id)))
    ) THEN RAISE EXCEPTION 'ESCOPO_NAO_AUTORIZADO'; END IF;
  IF v_c.updated_at IS DISTINCT FROM p_atualizado_em THEN
    RAISE EXCEPTION 'VERSAO_DESATUALIZADA';
  END IF;
  IF p_acao='arquivar' THEN
    IF v_c.arquivado_em IS NOT NULL THEN RAISE EXCEPTION 'CHAMADO_JA_ARQUIVADO'; END IF;
    IF length(trim(coalesce(p_motivo,'')))<3 OR length(p_motivo)>500 THEN
      RAISE EXCEPTION 'MOTIVO_OBRIGATORIO';
    END IF;
    UPDATE public.chamados SET arquivado_em=v_now,
      arquivado_por_usuario_id=v_user.id,arquivado_por_nome=v_user.nome,
      arquivado_motivo=trim(p_motivo),updated_at=v_now
    WHERE id=p_chamado_id;
  ELSE
    IF v_c.arquivado_em IS NULL THEN RAISE EXCEPTION 'CHAMADO_NAO_ARQUIVADO'; END IF;
    UPDATE public.chamados SET arquivado_em=NULL,
      arquivado_por_usuario_id=NULL,arquivado_por_nome=NULL,
      arquivado_motivo=NULL,updated_at=v_now
    WHERE id=p_chamado_id;
  END IF;
  INSERT INTO public.chamado_historico
    (chamado_id,status,mensagem,observacao,usuario_nome,cor)
  VALUES(p_chamado_id,v_c.status,
    CASE WHEN p_acao='arquivar' THEN 'Chamado arquivado' ELSE 'Chamado restaurado' END,
    CASE WHEN p_acao='arquivar' THEN trim(p_motivo)
      ELSE 'Restaurado do arquivo; excluido anteriormente por '||
        coalesce(v_c.arquivado_por_nome,'usuario nao identificado')||
        ': '||coalesce(v_c.arquivado_motivo,'sem motivo') END,
    v_user.nome,'#475569');
  INSERT INTO public.auditoria(consorcio_id,usuario_responsavel,acao,detalhes)
  VALUES(v_c.consorcio_id,v_user.nome,'V19_CHAMADO_'||upper(p_acao),
    'Protocolo '||v_c.protocolo||' | usuario_id '||v_user.id::text);
  RETURN jsonb_build_object('ok',true,'acao',p_acao,'protocolo',v_c.protocolo,
    'arquivado',p_acao='arquivar');
END $function$
;
COMMIT;
