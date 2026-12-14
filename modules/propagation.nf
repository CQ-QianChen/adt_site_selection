include { toYaml } from './utils.nf'

process PROPAGATION {
    conda "$projectDir/decision_support_uq/environment.yaml"
    publishDir { outdir }, mode: 'copy'

    input:
    val outdir
    val propagation_opts
    path engine_dir

    output:
    path "propagation.h5", emit: propagation

    script:
    """
    echo "${toYaml(propagation_opts)}" > propagation_opts.yaml

    python -m nuctrans_fastuq.uq.propagation \
      --engine ${engine_dir}/engine.h5 \
      --config propagation_opts.yaml \
      --output propagation.h5
    """
}
