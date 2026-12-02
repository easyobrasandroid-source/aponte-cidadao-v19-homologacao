-- V19 etapa 825: retirar ambiguidade entre aguardando material e garantia LED.
-- Nao altera chamados existentes; novos status materiais comuns bloqueados.
-- Retorno ate Recebido so se 0 planejamentos e 0 consumos da garantia,
-- com pausa SLA preservada, acesso tenant/empresa, trigger de historico.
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
    WHEN 'Novo' THEN v_status_normalizado IN ('Recebido','Em programação')
    WHEN 'Recebido' THEN v_status_normalizado IN ('Em programação','Em execução','Concluído')
    WHEN 'Em programação' THEN v_status_normalizado IN ('Recebido','Em execução','Concluído')
    WHEN 'Em execução' THEN v_status_normalizado IN ('Recebido','Em programação','Concluído')
    WHEN 'Aguard. material' THEN v_status_normalizado IN ('Recebido','Em programação','Em execução','Concluído')
    WHEN 'Aguardando material' THEN v_status_normalizado IN ('Recebido','Em programação','Em execução','Concluído')
    WHEN 'Em atraso' THEN v_status_normalizado IN ('Recebido','Em programação','Em execução','Concluído')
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
$function$
;
CREATE OR REPLACE FUNCTION public.v19_retornar_garantia_sem_materiais(p_chamado_id uuid, p_novo_status text, p_atualizado_em timestamp with time zone, p_status_esperado text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_chamado public.chamados%ROWTYPE;
  v_nome text;
  v_usuarios integer;
  v_agora timestamptz;
  v_inicio timestamptz;
  v_pausa_segundos bigint:=0;
  v_novo_status text;
  v_data_conclusao timestamptz;
  v_registro uuid;
  v_perfil text; v_cons uuid; v_emp uuid;
BEGIN
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'NAO_AUTENTICADO' USING ERRCODE='42501';
  END IF;
  SELECT count(*) INTO v_usuarios FROM public.usuarios u
   WHERE u.auth_user_id=auth.uid() AND u.status='ativo';
  IF v_usuarios<>1 THEN
    RAISE EXCEPTION 'USUARIO_ATIVO_INVALIDO' USING ERRCODE='42501';
  END IF;
  SELECT u.nome,u.perfil,u.consorcio_id,u.empresa_id
    INTO v_nome,v_perfil,v_cons,v_emp
    FROM public.usuarios u
   WHERE u.auth_user_id=auth.uid() AND u.status='ativo';
  IF v_perfil NOT IN ('master','consorcio','empresa') THEN
    RAISE EXCEPTION 'PERFIL_SEM_PERMISSAO' USING ERRCODE='42501';
  END IF;
  IF p_chamado_id IS NULL OR p_atualizado_em IS NULL OR
     p_status_esperado IS NULL OR p_novo_status NOT IN
     ('Recebido','Em programação','Em execução') OR p_novo_status IS NULL THEN
    RAISE EXCEPTION 'PARAMETROS_INVALIDOS' USING ERRCODE='22023';
  END IF;

  SELECT * INTO v_chamado
    FROM public.chamados
   WHERE id=p_chamado_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'CHAMADO_NAO_ENCONTRADO' USING ERRCODE='22023';
  END IF;
  IF v_chamado.updated_at IS DISTINCT FROM p_atualizado_em OR
     v_chamado.status IS DISTINCT FROM p_status_esperado THEN
    RAISE EXCEPTION 'VERSAO_DESATUALIZADA_RECARREGUE'
      USING ERRCODE='40001';
  END IF;
  IF v_perfil='consorcio' AND
     (v_cons IS NULL OR v_cons IS DISTINCT FROM v_chamado.consorcio_id) THEN
    RAISE EXCEPTION 'CHAMADO_DE_OUTRO_CONSORCIO' USING ERRCODE='42501';
  END IF;
  IF v_perfil='empresa' AND
     (v_cons IS DISTINCT FROM v_chamado.consorcio_id OR
      v_emp IS NULL OR v_emp IS DISTINCT FROM v_chamado.empresa_id OR
      NOT EXISTS (
        SELECT 1 FROM public.empresas e
         JOIN public.empresa_cidades ec ON ec.empresa_id=e.id
         JOIN public.cidades ci ON ci.id=ec.cidade_id
        WHERE e.id=v_emp AND e.consorcio_id=v_cons AND e.status='ativo'
          AND ci.id=v_chamado.cidade_id
          AND ci.consorcio_id=v_cons AND ci.status='ativo'
      )) THEN
    RAISE EXCEPTION 'EMPRESA_NAO_AUTORIZADA_AO_CHAMADO' USING ERRCODE='42501';
  END IF;
  IF v_chamado.arquivado_em IS NOT NULL THEN
    RAISE EXCEPTION 'CHAMADO_ARQUIVADO' USING ERRCODE='22023';
  END IF;
  -- Qualquer planejamento ou consumo, inclusive ja devolvido, bloqueia.
  IF EXISTS (SELECT 1 FROM public.v19_garantia_planejamentos
             WHERE chamado_id=v_chamado.id)
     OR EXISTS (SELECT 1 FROM public.v19_garantia_consumos_chamados
             WHERE chamado_id=v_chamado.id) THEN
    RAISE EXCEPTION 'GARANTIA_COM_MATERIAL_VINCULADO' USING ERRCODE='22023';
  END IF;
  IF v_chamado.status<>'Aguardando Garantia LED'
     OR upper(btrim(coalesce(v_chamado.garantia_tipo,'')))<>'LED'
     OR v_chamado.completed_at IS NOT NULL
     OR v_chamado.sla_pausado IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'CHAMADO_NAO_ESTA_EM_GARANTIA_LED'
      USING ERRCODE='22023';
  END IF;

  v_agora:=clock_timestamp();
  v_nome:=coalesce(nullif(btrim(v_nome),''),'Usuario autenticado');

  IF true THEN
    -- Chamados que ja estavam aguardando garantia antes desta migracao
    -- nao possuem sla_pausa_inicio: recuperar inicio REAL do historico.
    v_inicio:=v_chamado.sla_pausa_inicio;
    IF v_inicio IS NULL THEN
      SELECT max(h.created_at) INTO v_inicio
        FROM public.chamado_historico h
       WHERE h.chamado_id=v_chamado.id
         AND h.mensagem='Encaminhamento para Garantia LED'
         AND h.status='Aguardando Garantia LED';
    END IF;
    IF v_inicio IS NULL OR v_inicio<v_chamado.created_at OR
       v_inicio>v_agora THEN
      RAISE EXCEPTION 'INICIO_PAUSA_NAO_COMPROVADO'
        USING ERRCODE='22023';
    END IF;
    v_pausa_segundos:=ceil(extract(epoch from(v_agora-v_inicio)))::bigint;
    -- Mantem os dados da triagem no historico (abaixo), mas remove
    -- a garantia ativa para reabilitar o fluxo operacional normal.
    UPDATE public.chamados
       SET status=p_novo_status,
           sla_pausado=false,
           sla_pausa_inicio=NULL,
           sla_pausa_acumulada_segundos=
             coalesce(v_chamado.sla_pausa_acumulada_segundos,0)+v_pausa_segundos,
           garantia_tipo=NULL,
           garantia_obs=NULL,
           garantia_dt=NULL,
           garantia_user=NULL,
           updated_at=v_agora
     WHERE id=v_chamado.id
    RETURNING id INTO v_registro;
    v_novo_status:=p_novo_status;
    INSERT INTO public.chamado_historico
      (chamado_id,status,mensagem,observacao,usuario_nome)
    VALUES(
      v_chamado.id,
      p_novo_status,
      'Correção de encaminhamento Garantia LED sem materiais',
      'Encaminhamento anterior: '||coalesce(v_chamado.garantia_obs,'Sem observacao')||
       E'\nPausa contabilizada: '||v_pausa_segundos::text||' segundos.',
      v_nome
    );

  END IF;

  IF v_registro IS DISTINCT FROM v_chamado.id THEN
    RAISE EXCEPTION 'OPERACAO_NAO_CONFIRMADA' USING ERRCODE='40001';
  END IF;
  RETURN jsonb_build_object(
    'ok',true,'id',v_chamado.id,'status',v_novo_status,
    'updated_at',v_agora,'completed_at',v_data_conclusao,
    'sla_pausado',false,
    'pausa_segundos_registrados',v_pausa_segundos
  );
END;
$function$
;
REVOKE ALL ON FUNCTION public.v19_retornar_garantia_sem_materiais(uuid,text,timestamptz,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.v19_retornar_garantia_sem_materiais(uuid,text,timestamptz,text) TO authenticated;
-- Fechar rota antiga do Master sem alterar suas demais regras de conclusão.
CREATE OR REPLACE FUNCTION public.v19_gerenciar_garantia_master(p_chamado_id uuid, p_acao text, p_atualizado_em timestamp with time zone, p_status_esperado text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_chamado public.chamados%ROWTYPE;
  v_nome text;
  v_usuarios integer;
  v_agora timestamptz;
  v_inicio timestamptz;
  v_pausa_segundos bigint:=0;
  v_novo_status text;
  v_data_conclusao timestamptz;
  v_registro uuid;
BEGIN
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'NAO_AUTENTICADO' USING ERRCODE='42501';
  END IF;
  SELECT count(*),max(u.nome)
    INTO v_usuarios,v_nome
    FROM public.usuarios u
   WHERE u.auth_user_id=auth.uid()
     AND u.status='ativo' AND u.perfil='master';
  IF v_usuarios<>1 THEN
    RAISE EXCEPTION 'APENAS_MASTER_PODE_EXECUTAR_ESTA_ACAO'
      USING ERRCODE='42501';
  END IF;
  IF p_chamado_id IS NULL OR p_atualizado_em IS NULL OR
     p_status_esperado IS NULL OR p_acao NOT IN ('retomar','concluir')
     OR p_acao IS NULL THEN
    RAISE EXCEPTION 'PARAMETROS_INVALIDOS' USING ERRCODE='22023';
  END IF;

  SELECT * INTO v_chamado
    FROM public.chamados
   WHERE id=p_chamado_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'CHAMADO_NAO_ENCONTRADO' USING ERRCODE='22023';
  END IF;
  IF v_chamado.updated_at IS DISTINCT FROM p_atualizado_em OR
     v_chamado.status IS DISTINCT FROM p_status_esperado THEN
    RAISE EXCEPTION 'VERSAO_DESATUALIZADA_RECARREGUE'
      USING ERRCODE='40001';
  END IF;
  IF v_chamado.status<>'Aguardando Garantia LED'
     OR upper(btrim(coalesce(v_chamado.garantia_tipo,'')))<>'LED'
     OR v_chamado.completed_at IS NOT NULL
     OR v_chamado.sla_pausado IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'CHAMADO_NAO_ESTA_EM_GARANTIA_LED'
      USING ERRCODE='22023';
  END IF;

  -- Mesmo o fluxo legado do Master não pode retomar garantia
  -- com material planejado/consumido (inclusive devolvido).
  IF p_acao='retomar' THEN
    IF v_chamado.arquivado_em IS NOT NULL OR
       EXISTS (SELECT 1 FROM public.v19_garantia_planejamentos
               WHERE chamado_id=v_chamado.id) OR
       EXISTS (SELECT 1 FROM public.v19_garantia_consumos_chamados
               WHERE chamado_id=v_chamado.id) THEN
      RAISE EXCEPTION 'GARANTIA_COM_MATERIAL_VINCULADO_OU_ARQUIVADA'
        USING ERRCODE='22023';
    END IF;
  END IF;
  v_agora:=clock_timestamp();
  v_nome:=coalesce(nullif(btrim(v_nome),''),'Administrador Master');

  IF p_acao='retomar' THEN
    -- Chamados que ja estavam aguardando garantia antes desta migracao
    -- nao possuem sla_pausa_inicio: recuperar inicio REAL do historico.
    v_inicio:=v_chamado.sla_pausa_inicio;
    IF v_inicio IS NULL THEN
      SELECT max(h.created_at) INTO v_inicio
        FROM public.chamado_historico h
       WHERE h.chamado_id=v_chamado.id
         AND h.mensagem='Encaminhamento para Garantia LED'
         AND h.status='Aguardando Garantia LED';
    END IF;
    IF v_inicio IS NULL OR v_inicio<v_chamado.created_at OR
       v_inicio>v_agora THEN
      RAISE EXCEPTION 'INICIO_PAUSA_NAO_COMPROVADO'
        USING ERRCODE='22023';
    END IF;
    v_pausa_segundos:=ceil(extract(epoch from(v_agora-v_inicio)))::bigint;
    -- Mantem os dados da triagem no historico (abaixo), mas remove
    -- a garantia ativa para reabilitar o fluxo operacional normal.
    UPDATE public.chamados
       SET status='Em execução',
           sla_pausado=false,
           sla_pausa_inicio=NULL,
           sla_pausa_acumulada_segundos=
             coalesce(v_chamado.sla_pausa_acumulada_segundos,0)+v_pausa_segundos,
           garantia_tipo=NULL,
           garantia_obs=NULL,
           garantia_dt=NULL,
           garantia_user=NULL,
           updated_at=v_agora
     WHERE id=v_chamado.id
    RETURNING id INTO v_registro;
    v_novo_status:='Em execução';
    INSERT INTO public.chamado_historico
      (chamado_id,status,mensagem,observacao,usuario_nome)
    VALUES(
      v_chamado.id,
      'Em execução',
      'Retomada da execução após Garantia LED',
      'Encaminhamento anterior: '||coalesce(v_chamado.garantia_obs,'Sem observacao')||
       E'\nPausa contabilizada: '||v_pausa_segundos::text||' segundos.',
      v_nome
    );
  ELSE
    UPDATE public.chamados
       SET status='Concluído',
           completed_at=v_agora,
           updated_at=v_agora
     WHERE id=v_chamado.id
    RETURNING id,completed_at INTO v_registro,v_data_conclusao;
    v_novo_status:='Concluído';
    INSERT INTO public.chamado_historico
      (chamado_id,status,mensagem,observacao,usuario_nome)
    VALUES(
      v_chamado.id,
      'Concluído',
      'Garantia LED concluída pelo Administrador Master',
      'Conclusão administrativa de chamado em garantia LED.',
      v_nome
    );
  END IF;

  IF v_registro IS DISTINCT FROM v_chamado.id THEN
    RAISE EXCEPTION 'OPERACAO_NAO_CONFIRMADA' USING ERRCODE='40001';
  END IF;
  RETURN jsonb_build_object(
    'ok',true,'id',v_chamado.id,'status',v_novo_status,
    'updated_at',v_agora,'completed_at',v_data_conclusao,
    'sla_pausado',(p_acao='concluir'),
    'pausa_segundos_registrados',v_pausa_segundos
  );
END;
$function$
;
COMMIT;