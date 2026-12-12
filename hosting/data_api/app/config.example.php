<?php
// Shape of app/config.php. You never write this file by hand: the deploy workflow
// (.github/workflows/data_api.yml) writes it from the GitHub secrets on every deploy.
// The real config.php is never in git (see hosting/data_api/.gitignore).
return [
    'db_host' => 'localhost',          // Hostinger: "localhost" for the same account
    'db_port' => 3306,
    'db_name' => 'u000000000_gmwf_data',
    'db_user' => 'u000000000_gmwf_api',
    'db_password' => '...',
    'firebase_project_id' => 'gmwf-8fc4c',
    'admin_token' => '...',            // 32+ random characters; health detail + backups
    'allowed_origins' => ['https://erp.gmwf.pk'], // web app addresses (CORS)
    'backup_keep' => 30,
];
