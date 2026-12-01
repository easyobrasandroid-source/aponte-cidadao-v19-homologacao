-- V19 etapa 820: janela de reincidência limitada a 30 dias corridos (720 horas).
-- Desde conclusao do chamado anterior ate abertura do novo chamado.
-- Sem prazo minimo: intervalo estritamente positivo e ate 30 dias inclusive.
-- Nao altera chamados, historicos, RLS, protolocos, SLA, estoque ou frontend.
-- Chamados que reincidiram dentro da janela permanecem no historico, mesmo apos 30 dias do ocorrido.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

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
 AND n.created_at <= p.completed_at + INTERVAL '30 days'
 AND p.bairro_chave=n.bairro_chave AND p.endereco_chave=n.endereco_chave
 AND length(n.endereco_chave)>=8
 AND ((NOT n.sem_numero_confiavel AND NOT p.sem_numero_confiavel)
  OR (n.latitude IS NOT NULL AND n.longitude IS NOT NULL
      AND p.latitude IS NOT NULL AND p.longitude IS NOT NULL
      AND abs(n.latitude-p.latitude)<=0.00025
      AND abs(n.longitude-p.longitude)<=0.00025));
REVOKE ALL ON public.v19_reincidencias FROM PUBLIC, anon;
GRANT SELECT ON public.v19_reincidencias TO authenticated;

-- Guardas: garantir janela e security_invoker=true.
DO $v19_verificar$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_class WHERE oid='public.v19_reincidencias'::regclass
                 AND 'security_invoker=true'=ANY(reloptions)) THEN
    RAISE EXCEPTION 'VIEW_RLS_NAO_PRESERVADA';
  END IF;
  IF position('30 days' in pg_get_viewdef('public.v19_reincidencias'::regclass, true))=0 THEN
    RAISE EXCEPTION 'JANELA_30_DIAS_NAO_APLICADA';
  END IF;
END $v19_verificar$;
COMMIT;
