-- V19 817: 3 alterações: código curto ADICIONAL, arquivamento por autor, reincidência calculada
-- Código legado preservado sem UPDATE; fotos, estoque, SLA e histórico não são alterados.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='60s';

ALTER TABLE public.chamados ADD COLUMN protocolo_curto text GENERATED ALWAYS AS (
 (CASE consorcio_id
  WHEN '73cc692f-d184-488c-b289-b73f774a303d'::uuid THEN 'CV'
  WHEN '8fb9ffc2-9b36-43d2-8809-c6f26a943db3'::uuid THEN 'CP'
  ELSE 'AP' END)
 || lpad(((extract(year from created_at AT TIME ZONE 'UTC')::integer)%100)::text,2,'0')
 || '-' || upper(substr(replace(id::text,'-',''),1,12))
) STORED;
ALTER TABLE public.chamados ADD CONSTRAINT v19_protocolo_curto_formato CHECK
 (protocolo_curto ~ '^(CV|CP|AP)[0-9]{2}-[A-F0-9]{12}$');
CREATE UNIQUE INDEX v19_chamados_protocolo_curto_unique ON public.chamados(protocolo_curto);
CREATE OR REPLACE FUNCTION public.consultar_protocolo(p_protocolo text, p_consorcio_id uuid)
 RETURNS TABLE(protocolo text, tipo text, status text, created_at timestamp with time zone, cidade text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT
        CASE WHEN btrim(p_protocolo)=c.protocolo_curto
          THEN c.protocolo_curto ELSE c.protocolo END AS protocolo,
        c.tipo,
        c.status,
        c.created_at,
        ci.nome AS cidade
    FROM public.chamados c
    JOIN public.cidades ci
        ON ci.id = c.cidade_id
       AND ci.consorcio_id = c.consorcio_id
    JOIN public.portal_configuracoes pc
        ON pc.consorcio_id = c.consorcio_id
    WHERE
        c.consorcio_id = p_consorcio_id
        AND (
          (btrim(p_protocolo) ~ '^V19P-[A-F0-9]{32}
        AND c.origem = 'Público'
        AND pc.portal_ativo IS TRUE
        AND pc.consulta_protocolo_ativo IS TRUE
    LIMIT 1;
$function$

            AND c.protocolo=btrim(p_protocolo))
          OR
          (btrim(p_protocolo) ~ '^(CV|CP)[0-9]{2}-[A-F0-9]{12}
        AND c.origem = 'Público'
        AND pc.portal_ativo IS TRUE
        AND pc.consulta_protocolo_ativo IS TRUE
    LIMIT 1;
$function$

            AND c.protocolo_curto=btrim(p_protocolo))
        )
        AND c.origem = 'Público'
        AND pc.portal_ativo IS TRUE
        AND pc.consulta_protocolo_ativo IS TRUE
    LIMIT 1;
$function$;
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
END $function$;

CREATE OR REPLACE VIEW public.v19_reincidencias WITH (security_invoker=true) AS
WITH normalizados AS (
 SELECT c.id,c.consorcio_id,c.cidade_id,c.cidade,c.bairro,c.endereco,c.latitude,c.longitude,
        c.tipo,c.status,c.created_at,c.completed_at,c.arquivado_em,c.protocolo_curto,
        regexp_replace(translate(lower(btrim(coalesce(c.endereco,''))),
         'áàâãäéèêëíìîïóòôõöúùûüç','aaaaaeeeeiiiiooooouuuuc'), '[^a-z0-9]+','','g') AS endereco_chave,
        regexp_replace(translate(lower(btrim(coalesce(c.bairro,''))),
         'áàâãäéèêëíìîïóòôõöúùûüç','aaaaaeeeeiiiiooooouuuuc'), '[^a-z0-9]+','','g') AS bairro_chave,
        (c.endereco IS NULL OR btrim(c.endereco)='' OR
         c.endereco !~* ',\s*n[º°o.]?\s*[^,]{1,20}$' OR
         c.endereco ~* ',\s*n[º°o.]?\s*(0|s/?n|sem numero|sem número)\s*$') AS sem_numero_confiavel
 FROM public.chamados c
)
SELECT
 n.id AS chamado_id,n.protocolo_curto AS protocolo,n.consorcio_id,n.cidade_id,
 n.cidade,n.bairro,n.endereco,n.tipo AS tipo_atual,n.created_at AS nova_abertura,
 p.id AS chamado_anterior_id,p.protocolo_curto AS protocolo_anterior,
 p.tipo AS tipo_anterior,p.created_at AS abertura_anterior,
 p.completed_at AS conclusao_anterior,p.arquivado_em IS NOT NULL AS anterior_arquivado,
 greatest(0,floor(extract(epoch FROM (n.created_at-p.completed_at))/86400)::integer) AS dias_apos_conclusao,
 (n.tipo=p.tipo) AS mesmo_problema
FROM normalizados n
JOIN normalizados p ON p.consorcio_id=n.consorcio_id AND p.cidade_id=n.cidade_id
 AND p.id<>n.id AND p.status='Concluído' AND p.completed_at IS NOT NULL
 AND p.completed_at<n.created_at
 AND p.bairro_chave=n.bairro_chave AND p.endereco_chave=n.endereco_chave
 AND length(n.endereco_chave)>=8
 AND ((NOT n.sem_numero_confiavel AND NOT p.sem_numero_confiavel)
  OR (n.latitude IS NOT NULL AND n.longitude IS NOT NULL
      AND p.latitude IS NOT NULL AND p.longitude IS NOT NULL
      AND abs(n.latitude-p.latitude)<=0.00025
      AND abs(n.longitude-p.longitude)<=0.00025));
REVOKE ALL ON public.v19_reincidencias FROM PUBLIC,anon;
GRANT SELECT ON public.v19_reincidencias TO authenticated;
COMMIT;