-- V19 821: protocolo SOMENTE NUMERICO para novos chamados, data SP DDMMYYYY + 5 digitos.
-- Sequencia GLOBAL diaria: compartilha contador entre CISVERDE e CISCAPARAO.
-- Protocolo legado + protocolo_curto antigos preservados; nenhum backfill historico.
-- Prefixo numerico de 13 digitos, 99999 atendimentos/dia.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='60s';

CREATE TABLE IF NOT EXISTS public.v19_protocolo_sequencia_diaria(
  data_local date PRIMARY KEY,
  ultimo_numero integer NOT NULL CHECK (ultimo_numero BETWEEN 1 AND 99999)
);
ALTER TABLE public.v19_protocolo_sequencia_diaria ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.v19_protocolo_sequencia_diaria FROM PUBLIC, anon, authenticated;

ALTER TABLE public.chamados ADD COLUMN IF NOT EXISTS protocolo_numerico text;
ALTER TABLE public.chamados ADD CONSTRAINT v19_protocolo_numerico_formato
 CHECK(protocolo_numerico IS NULL OR protocolo_numerico ~ '^[0-9]{13}$');
CREATE UNIQUE INDEX v19_protocolo_numerico_unico
 ON public.chamados(protocolo_numerico) WHERE protocolo_numerico IS NOT NULL;

CREATE OR REPLACE FUNCTION public.v19_atribuir_protocolo_numerico()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE v_dia date; v_num integer;
BEGIN
  IF TG_OP <> 'INSERT' THEN RAISE EXCEPTION 'TRIGGER_APENAS_INSERCAO'; END IF;
  -- Data do servidor, não do dispositivo que abriu o chamado.
  v_dia := (NEW.created_at AT TIME ZONE 'America/Sao_Paulo')::date;
  INSERT INTO public.v19_protocolo_sequencia_diaria(data_local,ultimo_numero)
  VALUES(v_dia,1)
  ON CONFLICT(data_local) DO UPDATE
  SET ultimo_numero=public.v19_protocolo_sequencia_diaria.ultimo_numero+1
  RETURNING ultimo_numero INTO v_num;
  IF v_num NOT BETWEEN 1 AND 99999 THEN RAISE EXCEPTION 'LIMITE_DIARIO_PROTOCOLOS'; END IF;
  NEW.protocolo_numerico:=to_char(v_dia,'DDMMYYYY')||lpad(v_num::text,5,'0');
  RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION public.v19_atribuir_protocolo_numerico() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER trg_v19_protocolo_numerico
 BEFORE INSERT ON public.chamados
 FOR EACH ROW EXECUTE FUNCTION public.v19_atribuir_protocolo_numerico();

CREATE OR REPLACE FUNCTION public.consultar_protocolo(p_protocolo text, p_consorcio_id uuid)
 RETURNS TABLE(protocolo text, tipo text, status text, created_at timestamp with time zone, cidade text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT
        CASE WHEN btrim(p_protocolo)=c.protocolo_numerico THEN c.protocolo_numerico WHEN btrim(p_protocolo)=c.protocolo_curto THEN c.protocolo_curto ELSE c.protocolo END AS protocolo,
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
          (btrim(p_protocolo) ~ '^V19P-[A-F0-9]{32}$'
            AND c.protocolo=btrim(p_protocolo))
          OR
          (btrim(p_protocolo) ~ '^(CV|CP)[0-9]{2}-[A-F0-9]{12}$'
            AND c.protocolo_curto=btrim(p_protocolo))
          OR
          (btrim(p_protocolo) ~ '^[0-9]{13}
        )
        AND c.origem = 'Público'
        AND pc.portal_ativo IS TRUE
        AND pc.consulta_protocolo_ativo IS TRUE
    LIMIT 1;
$function$;
 AND c.protocolo_numerico=btrim(p_protocolo))
        )
        AND c.origem = 'Público'
        AND pc.portal_ativo IS TRUE
        AND pc.consulta_protocolo_ativo IS TRUE
    LIMIT 1;
$function$;

CREATE OR REPLACE VIEW public.v19_reincidencias WITH (security_invoker=true) AS
WITH normalizados AS (
 SELECT c.id,c.consorcio_id,c.cidade_id,c.cidade,c.bairro,c.endereco,c.latitude,c.longitude,
        c.tipo,c.status,c.created_at,c.completed_at,c.arquivado_em,c.protocolo_curto,c.protocolo_numerico,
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
 n.id AS chamado_id,coalesce(n.protocolo_numerico,n.protocolo_curto) AS protocolo,n.consorcio_id,n.cidade_id,
 n.cidade,n.bairro,n.endereco,n.tipo AS tipo_atual,n.created_at AS nova_abertura,
 p.id AS chamado_anterior_id,coalesce(p.protocolo_numerico,p.protocolo_curto) AS protocolo_anterior,
 p.tipo AS tipo_anterior,p.created_at AS abertura_anterior,
 p.completed_at AS conclusao_anterior,p.arquivado_em IS NOT NULL AS anterior_arquivado,
 greatest(0,floor(extract(epoch FROM (n.created_at-p.completed_at))/86400)::integer) AS dias_apos_conclusao,
 (n.tipo=p.tipo) AS mesmo_problema
FROM normalizados n
JOIN normalizados p ON p.consorcio_id=n.consorcio_id AND p.cidade_id=n.cidade_id
 AND p.id<>n.id AND p.status='Concluído' AND p.completed_at IS NOT NULL
 AND p.completed_at<n.created_at
 AND n.created_at <= p.completed_at + INTERVAL '30 days'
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
