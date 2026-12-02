nina - identidad, inventario y acceso SSH de los nodos.
El registro se guarda en ~/.nina-registry/nodes.db. Usa nya para ejecutar comandos y transferir archivos.
Sin argumentos, ejecuta nina all. Confirma las huellas SSH por un canal independiente.

OPERACIONES OCASIONALES
  nina github-key --add           Autoriza la clave de este nodo en GitHub
  nina github-key [--check]       Comprueba si GitHub reconoce la clave
  nina bootstrap-keys             Coordina claves SSH con los pares activos
  nina all                        Registra este nodo y coordina sus claves
  nina self-register              Registra o actualiza este nodo
  nina ssh-setup <alias>           Instala y verifica la clave en un par
  nina devices hostkey-accept <alias> <huella-SHA256>
                                  Acepta una huella si coincide con un escaneo nuevo
  nina devices hostkey-refresh    Compara las huellas sin cambiar la confianza
  nina distribute                 Actualiza el registro en los pares activos

CONSULTA Y GESTION
  nina identity show             Imprime ID y alias locales para otros comandos
  nina identity alias <id>       Resuelve un ID registrado a su alias
  nina identity prefix           Imprime el prefijo estable de esta identidad
  nina identity letter           Imprime la letra corta asignada al nodo
  nina identity letter set A      Cambia la letra local si esta libre
  nina identity letter set db1 C  Asigna la letra a un nodo registrado
  nina --help                     Muestra esta ayuda
  nina devices --help             Muestra los comandos de gestion
  nina devices refresh-ips        Actualiza direcciones desde Tailscale
  nina devices all                Lista todos los nodos y sus estados
  nina devices [list]              Lista este nodo y los pares activos
  nina status [--remote-only]      Emite alias, host, usuario, puerto, tipo y SO
