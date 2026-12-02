-- V19 etapa 823: permitir retorno operacional para Em programação.
-- Preserva as mesmas regras de perfil/empresa/consorcio, bloqueios de
-- concluidos, garantia, arquivados, historico pelo trigger e SLA original.
-- Nenhum chamado existente e alterado por esta migracao.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='60s';
CREATE OR REPLACE FUNCTION public.v19_atualizar_status_chamado(p_chamado_id uuid, p_novo_status text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$

DECLARE
  v_perfil text;
  v_consorcio uuid;
  v_empresa uuid;
  v_status_anterior text;
  v_protocolo text;
  v_consorcio_chamado uuid;
  v_empresa_chamado uuid;
  v_cidade_chamado uuid;
  v_status_normalizado text :=
    btrim(coalesce(p_novo_status, ''));
  v_data_abertura timestamptz;
  v_data_conclusao timestamptz;
  v_status_conclusao timestamptz;
  v_garantia_tipo text;
  v_agora timestamptz;
  v_allowed boolean := false;

BEGIN

  -- Identifica autenticacao

  IF auth.uid() IS NULL
    OR auth.role() IS DISTINCT FROM 'authenticated'
  THEN
    RAISE EXCEPTION 'NAO_AUTENTICADO'
      USING ERRCODE = '42501';
  END IF;

  -- Valida os status aceitos

  IF p_chamado_id IS NULL
    OR v_status_normalizado NOT IN (
      'Recebido',
      'Em programação',
      'Em execução',
      'Aguard. material',
      'Concluído'
    )
  THEN
    RAISE EXCEPTION 'CHAMADO_OU_STATUS_INVALIDO'
      USING ERRCODE = '22023';
  END IF;

  -- Recupera perfil do usuario

  SELECT
    u.perfil,
    u.consorcio_id,
    u.empresa_id
  INTO
    v_perfil,
    v_consorcio,
    v_empresa
  FROM public.usuarios u
  WHERE u.auth_user_id = auth.uid()
    AND u.status = 'ativo';

  IF NOT FOUND
    OR v_perfil NOT IN (
      'master', 'consorcio', 'empresa'
    )
  THEN
    RAISE EXCEPTION 'PERFIL_NAO_AUTORIZADO'
      USING ERRCODE = '42501';
  END IF;

  -- Bloqueia o registro durante a operacao

  SELECT
    c.status,
    c.protocolo,
    c.consorcio_id,
    c.empresa_id,
    c.cidade_id,
    c.created_at,
    c.completed_at,
    c.garantia_tipo
  INTO
    v_status_anterior,
    v_protocolo,
    v_consorcio_chamado,
    v_empresa_chamado,
    v_cidade_chamado,
    v_data_abertura,
    v_status_conclusao,
    v_garantia_tipo
  FROM public.chamados c
  WHERE c.id = p_chamado_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CHAMADO_NAO_ENCONTRADO'
      USING ERRCODE = '42501';
  END IF;

  -- Controle por perfil

  IF v_perfil = 'master' THEN
    NULL;

  ELSIF v_perfil = 'consorcio' THEN

    IF v_consorcio IS DISTINCT FROM
       v_consorcio_chamado
    THEN
      RAISE EXCEPTION 'CHAMADO_DE_OUTRO_CONSORCIO'
        USING ERRCODE = '42501';
    END IF;

  ELSE

    -- Empresa somente altera chamado atribuido
    -- a ela e em municipio autorizado.

    IF v_consorcio IS DISTINCT FROM
       v_consorcio_chamado
      OR v_empresa IS NULL
      OR v_empresa IS DISTINCT FROM
         v_empresa_chamado
      OR NOT EXISTS (
        SELECT 1
        FROM public.empresas e
        JOIN public.empresa_cidades ec
          ON ec.empresa_id = e.id
        JOIN public.cidades cid
          ON cid.id = ec.cidade_id
        WHERE e.id = v_empresa
          AND e.consorcio_id = v_consorcio
          AND e.status = 'ativo'
          AND cid.id = v_cidade_chamado
          AND cid.consorcio_id = v_consorcio
          AND cid.status = 'ativo'
      )
    THEN
      RAISE EXCEPTION
        'EMPRESA_NAO_AUTORIZADA_AO_CHAMADO'
        USING ERRCODE = '42501';
    END IF;

  END IF;

  -- Chamados em garantia usam RPC especifica
  -- Chamados concluidos nao podem ser reabertos

  IF v_status_anterior IN (
      'Concluído',
      'Aguardando Garantia LED'
    )
    OR v_status_conclusao IS NOT NULL
    OR nullif(
      btrim(coalesce(v_garantia_tipo, '')),
      ''
    ) IS NOT NULL
  THEN
    RAISE EXCEPTION
      'CHAMADO_USA_FLUXO_DE_GARANTIA_OU_JA_CONCLUIDO'
      USING ERRCODE = '22023';
  END IF;

  -- Regras de transicao

  v_allowed := CASE v_status_anterior

    WHEN 'Novo' THEN
      v_status_normalizado IN (
        'Recebido', 'Em programação'
      )

    WHEN 'Recebido' THEN
      v_status_normalizado IN (
        'Em programação',
        'Em execução',
        'Aguard. material',
        'Concluído'
      )

    WHEN 'Em programação' THEN
      v_status_normalizado IN (
        'Em execução',
        'Aguard. material',
        'Concluído'
      )

    WHEN 'Em execução' THEN
      v_status_normalizado IN (
        'Em programação', 'Aguard. material', 'Concluído'
      )

    WHEN 'Aguard. material' THEN
      v_status_normalizado IN (
        'Em programação', 'Em execução', 'Concluído'
      )

    WHEN 'Aguardando material' THEN
      v_status_normalizado IN (
        'Em programação', 'Em execução', 'Concluído'
      )

    WHEN 'Em atraso' THEN
      v_status_normalizado IN (
        'Em programação', 'Em execução', 'Concluído'
      )

    ELSE false

  END;

  IF NOT v_allowed THEN
    RAISE EXCEPTION
      'TRANSICAO_DE_STATUS_NAO_PERMITIDA'
      USING ERRCODE = '22023';
  END IF;

  -- Registra datas no servidor

  v_agora := clock_timestamp();

  IF v_agora < v_data_abertura THEN
    RAISE EXCEPTION
      'DATA_DE_ATUALIZACAO_INVALIDA'
      USING ERRCODE = '22023';
  END IF;

  v_data_conclusao :=
    CASE
      WHEN v_status_normalizado = 'Concluído'
      THEN v_agora
      ELSE NULL
    END;

  -- Atualiza o chamado

  UPDATE public.chamados
  SET
    status = v_status_normalizado,
    completed_at = v_data_conclusao,
    updated_at = v_agora
  WHERE id = p_chamado_id
    AND status IS NOT DISTINCT FROM
        v_status_anterior;

  IF NOT FOUND THEN
    RAISE EXCEPTION
      'ATUALIZACAO_NAO_CONFIRMADA';
  END IF;

  -- O trigger registra a transicao no historico

  RETURN jsonb_build_object(
    'ok', true,
    'protocolo', v_protocolo,
    'status_anterior', v_status_anterior,
    'status', v_status_normalizado,
    'executor_perfil', v_perfil,
    'completed_at', v_data_conclusao
  );

END
$function$;

COMMIT;
