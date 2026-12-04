-- V19 etapa 828: conclusao segura de varios chamados (sem atalho de estoque).
-- Chamados comuns continuam via v19_atualizar_status_chamado. A nova RPC
-- abaixo trata SOMENTE os chamados em Garantia LED sem material vinculado.
-- Em garantia com planejamento ou consumo: exige conclusao individual.
-- A RPC despacha para os fluxos JA HOMOLOGADOS por perfil e conserva historico.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

CREATE OR REPLACE FUNCTION public.v19_concluir_garantia_lote_sem_materiais(
    p_chamado_id uuid,
    p_atualizado_em timestamp with time zone
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $v19_828$
DECLARE
  v_c public.chamados%ROWTYPE;
  v_perfil text;
  v_consorcio uuid;
  v_empresa uuid;
  v_usuarios integer;
  v_resultado jsonb;
BEGIN
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'NAO_AUTENTICADO' USING ERRCODE='42501';
  END IF;
  SELECT count(*) INTO v_usuarios
    FROM public.usuarios u
   WHERE u.auth_user_id=auth.uid() AND u.status='ativo';
  IF v_usuarios<>1 THEN
    RAISE EXCEPTION 'USUARIO_ATIVO_INVALIDO' USING ERRCODE='42501';
  END IF;
  SELECT u.perfil,u.consorcio_id,u.empresa_id
    INTO v_perfil,v_consorcio,v_empresa
    FROM public.usuarios u
   WHERE u.auth_user_id=auth.uid() AND u.status='ativo';
  IF v_perfil NOT IN ('master','consorcio','empresa','garantia') THEN
    RAISE EXCEPTION 'PERFIL_SEM_PERMISSAO_CONCLUIR' USING ERRCODE='42501';
  END IF;
  IF p_chamado_id IS NULL OR p_atualizado_em IS NULL THEN
    RAISE EXCEPTION 'CHAMADO_E_VERSAO_OBRIGATORIOS' USING ERRCODE='22023';
  END IF;
  -- Mesmo bloqueio transacional ja adotado pelos caminhos de conclusao.
  SELECT * INTO v_c FROM public.chamados
   WHERE id=p_chamado_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'CHAMADO_NAO_AUTORIZADO' USING ERRCODE='42501';
  END IF;
  -- Bloquear acesso cruzado ANTES de expor estado, estoque ou versao.
  IF v_perfil<>'master' AND
     (v_consorcio IS NULL OR v_consorcio IS DISTINCT FROM v_c.consorcio_id) THEN
    RAISE EXCEPTION 'CHAMADO_NAO_AUTORIZADO' USING ERRCODE='42501';
  END IF;
  IF v_perfil='empresa' AND
     (v_empresa IS NULL OR v_empresa IS DISTINCT FROM v_c.empresa_id OR
      NOT EXISTS (
        SELECT 1 FROM public.empresas e
        JOIN public.empresa_cidades ec ON ec.empresa_id=e.id
        JOIN public.cidades ci ON ci.id=ec.cidade_id
        WHERE e.id=v_empresa
          AND e.consorcio_id=v_consorcio AND e.status='ativo'
          AND ci.id=v_c.cidade_id AND ci.consorcio_id=v_consorcio
          AND ci.status='ativo'
      )) THEN
    RAISE EXCEPTION 'EMPRESA_NAO_AUTORIZADA_AO_CHAMADO' USING ERRCODE='42501';
  END IF;
  IF v_c.updated_at IS DISTINCT FROM p_atualizado_em THEN
    RAISE EXCEPTION 'VERSAO_DESATUALIZADA_RECARREGUE' USING ERRCODE='40001';
  END IF;
  IF v_c.arquivado_em IS NOT NULL OR
     v_c.status<>'Aguardando Garantia LED' OR
     upper(btrim(coalesce(v_c.garantia_tipo,'')))<>'LED' OR
     v_c.completed_at IS NOT NULL OR v_c.sla_pausado IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'CHAMADO_NAO_ELEGIVEL_CONCLUSAO_EM_LOTE' USING ERRCODE='22023';
  END IF;
  -- Nunca concluir sem baixa material planejado/consumido.
  -- Um consumo devolvido continua no historico e tambem exige fluxo individual.
  IF EXISTS (SELECT 1 FROM public.v19_garantia_planejamentos p
             WHERE p.chamado_id=v_c.id)
     OR EXISTS (SELECT 1 FROM public.v19_garantia_consumos_chamados m
             WHERE m.chamado_id=v_c.id) THEN
    RAISE EXCEPTION 'GARANTIA_COM_MATERIAIS_EXIGE_CONCLUSAO_INDIVIDUAL'
      USING ERRCODE='22023';
  END IF;
  -- Reutiliza as RPCs existentes, com suas permissoes e trigger de historico.
  IF v_perfil='master' THEN
    SELECT public.v19_gerenciar_garantia_master(
      v_c.id,'concluir',v_c.updated_at,v_c.status) INTO v_resultado;
  ELSIF v_perfil='empresa' THEN
    SELECT public.v19_concluir_garantia(v_c.id) INTO v_resultado;
  ELSE
    SELECT public.v19_concluir_garantia_com_consumo(
      v_c.id,v_c.updated_at,'[]'::jsonb) INTO v_resultado;
  END IF;
  IF v_resultado->>'status' IS DISTINCT FROM 'Concluído' OR
     v_resultado->>'ok' IS DISTINCT FROM 'true' OR
     v_resultado->>'completed_at' IS NULL THEN
    RAISE EXCEPTION 'CONCLUSAO_NAO_CONFIRMADA' USING ERRCODE='40001';
  END IF;
  RETURN jsonb_build_object(
    'ok',true,'id',v_c.id,'status','Concluído',
    'completed_at',v_resultado->>'completed_at',
    'executor_perfil',v_perfil,
    'sem_consumo',true
  );
END;
$v19_828$;

REVOKE ALL ON FUNCTION public.v19_concluir_garantia_lote_sem_materiais(uuid,timestamptz)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.v19_concluir_garantia_lote_sem_materiais(uuid,timestamptz)
  TO authenticated;
COMMIT;